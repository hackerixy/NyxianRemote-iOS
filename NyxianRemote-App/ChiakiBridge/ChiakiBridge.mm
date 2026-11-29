#import "ChiakiBridge.h"

#import <arpa/inet.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <netinet/in.h>
#import <sys/socket.h>
#import <unistd.h>

#include <algorithm>
#include <chrono>
#include <cctype>
#include <cstring>
#include <mutex>
#include <sstream>
#include <string>

namespace {

constexpr uint16_t PS5_DISCOVERY_PORT = 9302;
constexpr uint16_t LOCAL_PORT_MIN = 9304;
constexpr uint16_t LOCAL_PORT_MAX = 9319;

constexpr char PS5_PROTOCOL_VERSION[] = "00030010";

std::mutex discoveryMutex;
std::string discoveryResult = "NO_CONSOLE_FOUND";

std::string trim(const std::string &value)
{
    const size_t first = value.find_first_not_of(" \t\r\n");

    if (first == std::string::npos)
        return "";

    const size_t last = value.find_last_not_of(" \t\r\n");

    return value.substr(first, last - first + 1);
}

std::string lowercase(std::string value)
{
    std::transform(
        value.begin(),
        value.end(),
        value.begin(),
        [](unsigned char c) {
            return static_cast<char>(std::tolower(c));
        }
    );

    return value;
}

bool parseDiscoveryResponse(
    const std::string &response,
    std::string &hostName,
    std::string &hostID
)
{
    std::istringstream stream(response);

    std::string line;

    if (!std::getline(stream, line))
        return false;

    line = trim(line);

    // Chiaki-ng accepts ready (200) and standby (620).
    if (line.find(" 200 ") == std::string::npos &&
        line.find(" 620 ") == std::string::npos)
    {
        return false;
    }

    std::string protocolVersion;
    std::string hostType;

    while (std::getline(stream, line))
    {
        line = trim(line);

        if (line.empty())
            continue;

        const size_t separator = line.find(':');

        if (separator == std::string::npos)
            continue;

        const std::string key =
            lowercase(trim(line.substr(0, separator)));

        const std::string value =
            trim(line.substr(separator + 1));

        if (key == "device-discovery-protocol-version")
        {
            protocolVersion = value;
        }
        else if (key == "host-type")
        {
            hostType = value;
        }
        else if (key == "host-name")
        {
            hostName = value;
        }
        else if (key == "host-id")
        {
            hostID = value;
        }
    }

    return protocolVersion == PS5_PROTOCOL_VERSION &&
           lowercase(hostType) == "ps5" &&
           !hostID.empty();
}

bool sendDiscoveryPacket(
    int socketFD,
    const sockaddr_in &destination
)
{
    // Chiaki-ng SRCH packet.
    // The terminating NUL is intentionally transmitted.

    static const char packet[] =
        "SRCH * HTTP/1.1\n"
        "device-discovery-protocol-version:00030010\n";

    const ssize_t sent = sendto(
        socketFD,
        packet,
        sizeof(packet),
        0,
        reinterpret_cast<const sockaddr *>(&destination),
        sizeof(destination)
    );

    return sent == static_cast<ssize_t>(sizeof(packet));
}

bool bindDiscoverySocket(int socketFD)
{
    for (
        uint16_t port = LOCAL_PORT_MIN;
        port <= LOCAL_PORT_MAX;
        ++port
    )
    {
        sockaddr_in localAddress{};

        localAddress.sin_family = AF_INET;
        localAddress.sin_addr.s_addr = htonl(INADDR_ANY);
        localAddress.sin_port = htons(port);

        if (
            bind(
                socketFD,
                reinterpret_cast<sockaddr *>(&localAddress),
                sizeof(localAddress)
            ) == 0
        )
        {
            return true;
        }
    }

    // If the preferred ports are unavailable, use an OS-assigned port.

    sockaddr_in localAddress{};

    localAddress.sin_family = AF_INET;
    localAddress.sin_addr.s_addr = htonl(INADDR_ANY);
    localAddress.sin_port = 0;

    return bind(
        socketFD,
        reinterpret_cast<sockaddr *>(&localAddress),
        sizeof(localAddress)
    ) == 0;
}

void sendBroadcasts(int socketFD)
{
    ifaddrs *interfaces = nullptr;

    if (getifaddrs(&interfaces) != 0)
        return;

    for (
        ifaddrs *interface = interfaces;
        interface != nullptr;
        interface = interface->ifa_next
    )
    {
        if (!interface->ifa_addr)
            continue;

        if (interface->ifa_addr->sa_family != AF_INET)
            continue;

        if (!(interface->ifa_flags & IFF_UP))
            continue;

        if (!(interface->ifa_flags & IFF_BROADCAST))
            continue;

        sockaddr_in destination{};

        destination.sin_family = AF_INET;
        destination.sin_port = htons(PS5_DISCOVERY_PORT);

        if (interface->ifa_broadaddr)
        {
            destination.sin_addr =
                reinterpret_cast<sockaddr_in *>(
                    interface->ifa_broadaddr
                )->sin_addr;
        }
        else
        {
            destination.sin_addr.s_addr =
                inet_addr("255.255.255.255");
        }

        sendDiscoveryPacket(socketFD, destination);
    }

    freeifaddrs(interfaces);

    // Also try the global broadcast address.

    sockaddr_in globalBroadcast{};

    globalBroadcast.sin_family = AF_INET;
    globalBroadcast.sin_port = htons(PS5_DISCOVERY_PORT);
    globalBroadcast.sin_addr.s_addr =
        inet_addr("255.255.255.255");

    sendDiscoveryPacket(socketFD, globalBroadcast);
}

} // namespace

extern "C" const char *nyxian_discover_ps5(void)
{
    std::lock_guard<std::mutex> lock(discoveryMutex);

    discoveryResult = "NO_CONSOLE_FOUND";

    const int socketFD = socket(
        AF_INET,
        SOCK_DGRAM,
        IPPROTO_UDP
    );

    if (socketFD < 0)
    {
        discoveryResult = "ERROR_SOCKET";
        return discoveryResult.c_str();
    }

    int broadcastEnabled = 1;

    if (
        setsockopt(
            socketFD,
            SOL_SOCKET,
            SO_BROADCAST,
            &broadcastEnabled,
            sizeof(broadcastEnabled)
        ) != 0
    )
    {
        close(socketFD);

        discoveryResult = "ERROR_BROADCAST";
        return discoveryResult.c_str();
    }

    if (!bindDiscoverySocket(socketFD))
    {
        close(socketFD);

        discoveryResult = "ERROR_BIND";
        return discoveryResult.c_str();
    }

    sendBroadcasts(socketFD);

    const auto start = std::chrono::steady_clock::now();

    constexpr auto timeout =
        std::chrono::seconds(5);

    while (
        std::chrono::steady_clock::now() - start < timeout
    )
    {
        fd_set readSet;

        FD_ZERO(&readSet);
        FD_SET(socketFD, &readSet);

        timeval waitTime{};

        waitTime.tv_sec = 0;
        waitTime.tv_usec = 300000;

        const int ready = select(
            socketFD + 1,
            &readSet,
            nullptr,
            nullptr,
            &waitTime
        );

        if (ready < 0)
        {
            if (errno == EINTR)
                continue;

            discoveryResult = "ERROR_NETWORK";
            break;
        }

        if (ready == 0)
            continue;

        char buffer[2048]{};

        sockaddr_in sender{};
        socklen_t senderLength = sizeof(sender);

        const ssize_t received = recvfrom(
            socketFD,
            buffer,
            sizeof(buffer) - 1,
            0,
            reinterpret_cast<sockaddr *>(&sender),
            &senderLength
        );

        if (received <= 0)
            continue;

        const std::string response(
            buffer,
            static_cast<size_t>(received)
        );

        std::string hostName;
        std::string hostID;

        if (
            !parseDiscoveryResponse(
                response,
                hostName,
                hostID
            )
        )
        {
            continue;
        }

        char ipAddress[INET_ADDRSTRLEN]{};

        if (
            inet_ntop(
                AF_INET,
                &sender.sin_addr,
                ipAddress,
                sizeof(ipAddress)
            ) == nullptr
        )
        {
            continue;
        }

        discoveryResult =
            "FOUND\n"
            "IP=" + std::string(ipAddress) + "\n" +
            "NAME=" +
                (hostName.empty()
                    ? "PlayStation 5"
                    : hostName) +
            "\nHOST_ID=" + hostID;

        close(socketFD);

        return discoveryResult.c_str();
    }

    close(socketFD);

    return discoveryResult.c_str();
}

@implementation ChiakiBridge

- (NSString *)engineStatus
{
    return @"PS5 discovery bridge initialized. Pairing and streaming are not yet integrated.";
}

@end

extern "C" const char *nyxian_chiaki_engine_status(void)
{
    return "PS5 discovery bridge initialized";
}
