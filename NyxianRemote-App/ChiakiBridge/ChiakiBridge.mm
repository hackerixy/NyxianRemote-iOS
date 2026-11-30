#import "ChiakiBridge.h"
#import <Foundation/Foundation.h>
#import <arpa/inet.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <netinet/in.h>
#import <sys/socket.h>
#import <unistd.h>

#include <cerrno>
#include <algorithm>
#include <chrono>
#include <cctype>
#include <cstring>
#include <sstream>
#include <filesystem>
#include <memory>
#include <mutex>
#include <optional>
#include <string>

#include "../ChiakiEngine/ios/ChiakiRecordStore.hpp"
#include "../ChiakiEngine/ios/ChiakiCredentialStore.hpp"
#include "../ChiakiEngine/ios/ChiakiDatacenterStore.hpp"
#include "../ChiakiEngine/ios/ChiakiConsoleStore.hpp"
#include "../ChiakiEngine/ios/ChiakiHTTPProvider.h"

#include "../ChiakiEngine/include/libchiaking/chiaki_ng.hpp"
#include "../ChiakiEngine/include/libchiaking/platform/default_factory.hpp"
#include "../ChiakiEngine/include/libchiaking/platform/crypto/openssl/provider.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/consoles/host.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/consoles/pairing.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/users/account_id.hpp"

using namespace libchiaking;
using namespace libchiaking::platform;
using namespace libchiaking::consoles;

namespace {

struct Runtime {
    nyxian::ChiakiRecordStore records;
    nyxian::ChiakiCredentialStore credentials;
    nyxian::ChiakiDatacenterStore datacenters;
    nyxian::ChiakiConsoleStore consoles;

    // FIX 1: OpenSSL provider requires the openssl namespace.
    openssl::OpenSslCryptoProvider crypto;

    nyxian::ChiakiHTTPProvider http;
    PlatformProviders providers;
    DefaultPlatformFactory platform;

    std::optional<ChiakiNg> engine;
    std::string status;

    Runtime()
    : records(storagePath()),
      credentials(records),
      datacenters(records),
      providers{.crypto=&crypto, .http=&http},
      platform(providers) {

        auto opened = ChiakiNg::open(
            platform,
            ChiakiNg::Stores{
                credentials,
                consoles,
                datacenters,
                nullptr,
                records
            }
        );

        if (!opened) {
            status = opened.error() == ChiakiNg::Missing::http
                ? "Chiaki-ng could not open: HTTP provider missing."
                : "Chiaki-ng could not open: cryptography provider missing.";
            return;
        }

        engine.emplace(std::move(*opened));

        auto usersLoaded = engine->users().welcome_back();
        auto consolesLoaded = engine->consoles().remember_saved();

        status = "Chiaki-ng ready. Secure HTTP and OpenSSL providers initialized.";

        if (!usersLoaded)
            status += " Saved users could not be loaded.";

        if (!consolesLoaded)
            status += " Saved consoles could not be loaded.";
    }

    static std::filesystem::path storagePath() {
        @autoreleasepool {
            NSFileManager *fm = NSFileManager.defaultManager;

            NSURL *url = [fm URLForDirectory:NSApplicationSupportDirectory
                                    inDomain:NSUserDomainMask
                           appropriateForURL:nil
                                      create:YES
                                       error:nil];

            NSURL *app = [url URLByAppendingPathComponent:@"NyxianRemote"
                                             isDirectory:YES];

            [fm createDirectoryAtURL:app
         withIntermediateDirectories:YES
                          attributes:nil
                               error:nil];

            return std::filesystem::path(
                app.path.UTF8String ?: "/tmp/NyxianRemote"
            );
        }
    }
};

std::mutex runtimeMutex;
std::unique_ptr<Runtime> runtime;

thread_local std::string resultBuffer;

Runtime *getRuntime() {
    std::lock_guard lock(runtimeMutex);

    if (!runtime)
        runtime = std::make_unique<Runtime>();

    return runtime.get();
}

void wipeString(std::string& value) {
    volatile char *bytes = value.empty() ? nullptr : value.data();

    for (std::size_t i = 0; i < value.size(); ++i)
        bytes[i] = 0;

    value.clear();
}

std::string pairingReasonText(PairingFailure::Reason reason) {
    switch (reason) {
        case PairingFailure::Reason::address_not_for_generation:
            return "The supplied address is not valid for this console generation.";

        case PairingFailure::Reason::unreachable:
            return "The PS5 could not be reached. Check that it is awake and on the same Wi-Fi network.";

        case PairingFailure::Reason::refused:
            return "The PS5 rejected the registration code. Generate a new code and try again.";

        case PairingFailure::Reason::unreadable_reply:
            return "The PS5 reply could not be authenticated or decrypted.";

        case PairingFailure::Reason::malformed:
            return "The PS5 returned an invalid registration response.";

        case PairingFailure::Reason::timed_out:
            return "The PS5 registration timed out.";

        case PairingFailure::Reason::cancelled:
            return "Registration was cancelled.";

        case PairingFailure::Reason::busy:
            return "The registration engine is busy. Try again.";

        case PairingFailure::Reason::not_saved:
            return "The PS5 accepted registration, but secure storage could not save the pairing keys.";

        case PairingFailure::Reason::remote_play_disabled:
            return "Remote Play is disabled on the PS5. Enable it in Settings and try again.";

        case PairingFailure::Reason::internet_pairing_missing:
            return "Internet pairing is not configured. Use the home network pairing flow.";

        case PairingFailure::Reason::unanswered:
            return "The account could not be verified for this operation.";

        case PairingFailure::Reason::not_available:
            return "A required Chiaki-ng platform service is unavailable.";

        case PairingFailure::Reason::needs_online_id:
            return "This console requires a signed-in PSN user.";

        case PairingFailure::Reason::session_playing:
            return "Stop the current Remote Play session before pairing.";
    }

    return "An unknown PS5 registration error occurred.";
}

const char *jsonResult(
    bool ok,
    const std::string& message,
    const std::string& name = {},
    const std::string& hardware = {}
) {
    @autoreleasepool {
        NSDictionary *payload = @{
            @"success": @(ok),
            @"message": [NSString stringWithUTF8String:message.c_str()] ?: @"",
            @"consoleName": [NSString stringWithUTF8String:name.c_str()] ?: @"",
            @"hardwareID": [NSString stringWithUTF8String:hardware.c_str()] ?: @""
        };

        NSData *data = [NSJSONSerialization dataWithJSONObject:payload
                                                       options:0
                                                         error:nil];

        NSString *json = data
            ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding]
            : @"{\"success\":false,\"message\":\"Unable to encode result\"}";

        resultBuffer = json.UTF8String ?: "{}";

        return resultBuffer.c_str();
    }
}

} // namespace


extern "C" const char *nyxian_chiaki_engine_status(void) {
    Runtime *r = getRuntime();

    resultBuffer = r->status;

    return resultBuffer.c_str();
}


extern "C" const char *nyxian_pair_ps5(
    const char *ip,
    const char *base64_account_id,
    const char *registration_pin
) {
    if (!ip || !base64_account_id || !registration_pin)
        return jsonResult(
            false,
            "Missing IP address, PSN account ID, or registration PIN."
        );

    Runtime *r = getRuntime();

    if (!r->engine)
        return jsonResult(false, r->status);

    const std::string hostText(ip);
    const std::string accountText(base64_account_id);

    auto accountID = AccountId::from_base64(accountText);

    if (!accountID)
        return jsonResult(
            false,
            "The Base64 PSN Account ID is invalid. It must decode to exactly 8 bytes."
        );

    std::string pinText(registration_pin);

    auto pin = PairingPin::parse(pinText);

    wipeString(pinText);

    if (!pin)
        return jsonResult(
            false,
            "The PS5 registration PIN must contain exactly 8 digits."
        );

    auto host = Host::create(hostText, Generation::ps5);

    if (!host)
        return jsonResult(false, "The console IP address is invalid.");

    auto user = r->engine->users().add_home_user(
        *accountID,
        "Nyxian Remote Play"
    );

    if (!user)
        return jsonResult(
            false,
            "Chiaki-ng could not create the local PSN account record."
        );

    // FIX 2: Current Chiaki-ng API requires a StopToken argument.
    auto paired = r->engine->consoles().pair_at_home(
        **user,
        *host,
        Generation::ps5,
        std::move(*pin),
        platform::StopToken{}
    );

    if (!paired) {
        const auto reason =
            static_cast<unsigned>(paired.error().reason);

        std::string message =
            pairingReasonText(paired.error().reason) +
            " (Chiaki error " +
            std::to_string(reason) +
            ").";

        if (paired.error().http_status) {
            message +=
                " Console HTTP status: " +
                std::to_string(*paired.error().http_status) +
                ".";
        }

        return jsonResult(false, message);
    }

    auto console = *paired;

    return jsonResult(
        true,
        "PS5 successfully registered. Pairing keys are stored securely in the iOS Keychain.",
        console->name(),
        console->hardware_id().text()
    );
}


@implementation ChiakiBridge

- (NSString *)engineStatus {
    return [NSString stringWithUTF8String:nyxian_chiaki_engine_status()]
        ?: @"Chiaki-ng status unavailable.";
}

@end


// ============================================================
// Existing PS5 LAN discovery implementation
// ============================================================

namespace {

constexpr uint16_t PS5_DISCOVERY_PORT = 9302;
constexpr uint16_t LOCAL_PORT_MIN = 9304;
constexpr uint16_t LOCAL_PORT_MAX = 9319;

constexpr char PS5_PROTOCOL_VERSION[] = "00030010";

std::mutex discoveryMutex;

std::string discoveryResult = "NO_CONSOLE_FOUND";


std::string trim(const std::string &value) {
    const size_t first = value.find_first_not_of(" \t\r\n");

    if (first == std::string::npos)
        return "";

    const size_t last = value.find_last_not_of(" \t\r\n");

    return value.substr(first, last - first + 1);
}


std::string lowercase(std::string value) {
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
) {
    std::istringstream stream(response);

    std::string line;

    if (!std::getline(stream, line))
        return false;

    line = trim(line);

    if (
        line.find(" 200 ") == std::string::npos &&
        line.find(" 620 ") == std::string::npos
    ) {
        return false;
    }

    std::string protocolVersion;
    std::string hostType;

    while (std::getline(stream, line)) {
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

        if (key == "device-discovery-protocol-version") {
            protocolVersion = value;
        }
        else if (key == "host-type") {
            hostType = value;
        }
        else if (key == "host-name") {
            hostName = value;
        }
        else if (key == "host-id") {
            hostID = value;
        }
    }

    return
        protocolVersion == PS5_PROTOCOL_VERSION &&
        lowercase(hostType) == "ps5" &&
        !hostID.empty();
}


bool sendDiscoveryPacket(
    int socketFD,
    const sockaddr_in &destination
) {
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


bool bindDiscoverySocket(int socketFD) {
    for (
        uint16_t port = LOCAL_PORT_MIN;
        port <= LOCAL_PORT_MAX;
        ++port
    ) {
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
        ) {
            return true;
        }
    }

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


void sendBroadcasts(int socketFD) {
    ifaddrs *interfaces = nullptr;

    if (getifaddrs(&interfaces) != 0)
        return;

    for (
        ifaddrs *interface = interfaces;
        interface != nullptr;
        interface = interface->ifa_next
    ) {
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

        if (interface->ifa_broadaddr) {
            destination.sin_addr =
                reinterpret_cast<sockaddr_in *>(
                    interface->ifa_broadaddr
                )->sin_addr;
        }
        else {
            destination.sin_addr.s_addr =
                inet_addr("255.255.255.255");
        }

        sendDiscoveryPacket(socketFD, destination);
    }

    freeifaddrs(interfaces);

    sockaddr_in globalBroadcast{};

    globalBroadcast.sin_family = AF_INET;
    globalBroadcast.sin_port = htons(PS5_DISCOVERY_PORT);

    globalBroadcast.sin_addr.s_addr =
        inet_addr("255.255.255.255");

    sendDiscoveryPacket(socketFD, globalBroadcast);
}

} // namespace


extern "C" const char *nyxian_discover_ps5(void) {
    std::lock_guard<std::mutex> lock(discoveryMutex);

    discoveryResult = "NO_CONSOLE_FOUND";

    const int socketFD = socket(
        AF_INET,
        SOCK_DGRAM,
        IPPROTO_UDP
    );

    if (socketFD < 0) {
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
    ) {
        close(socketFD);

        discoveryResult = "ERROR_BROADCAST";

        return discoveryResult.c_str();
    }

    if (!bindDiscoverySocket(socketFD)) {
        close(socketFD);

        discoveryResult = "ERROR_BIND";

        return discoveryResult.c_str();
    }

    sendBroadcasts(socketFD);

    const auto start = std::chrono::steady_clock::now();

    constexpr auto timeout = std::chrono::seconds(5);

    while (
        std::chrono::steady_clock::now() - start < timeout
    ) {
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

        if (ready < 0) {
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
        ) {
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
        ) {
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
