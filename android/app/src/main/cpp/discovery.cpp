#include <jni.h>
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <unistd.h>
#include <algorithm>
#include <chrono>
#include <cctype>
#include <cstring>
#include <sstream>
#include <string>

namespace {
constexpr uint16_t kDiscoveryPort = 9302;
constexpr char kProtocol[] = "00030010";

std::string trim(std::string value) {
    const auto first = value.find_first_not_of(" \t\r\n");
    if (first == std::string::npos) return {};
    const auto last = value.find_last_not_of(" \t\r\n");
    return value.substr(first, last - first + 1);
}
std::string lower(std::string value) {
    std::transform(value.begin(), value.end(), value.begin(),
        [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
    return value;
}
bool parse(const std::string& response, std::string& name, std::string& id) {
    std::istringstream stream(response);
    std::string line;
    if (!std::getline(stream, line)) return false;
    line = trim(line);
    if (line.find(" 200 ") == std::string::npos && line.find(" 620 ") == std::string::npos) return false;
    std::string version, type;
    while (std::getline(stream, line)) {
        line = trim(line);
        const auto colon = line.find(':');
        if (colon == std::string::npos) continue;
        const auto key = lower(trim(line.substr(0, colon)));
        const auto value = trim(line.substr(colon + 1));
        if (key == "device-discovery-protocol-version") version = value;
        else if (key == "host-type") type = value;
        else if (key == "host-name") name = value;
        else if (key == "host-id") id = value;
    }
    return version == kProtocol && lower(type) == "ps5" && !id.empty();
}
void sendSearch(int fd, const sockaddr_in& address) {
    static constexpr char packet[] = "SRCH * HTTP/1.1\ndevice-discovery-protocol-version:00030010\n";
    sendto(fd, packet, sizeof(packet) - 1, 0, reinterpret_cast<const sockaddr*>(&address), sizeof(address));
}
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeDiscover(JNIEnv* env, jclass) {
    const int fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (fd < 0) return env->NewStringUTF("ERROR_SOCKET");
    int enabled = 1;
    setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &enabled, sizeof(enabled));
    sockaddr_in local{}; local.sin_family = AF_INET; local.sin_addr.s_addr = htonl(INADDR_ANY); local.sin_port = 0;
    if (bind(fd, reinterpret_cast<sockaddr*>(&local), sizeof(local)) != 0) {
        close(fd); return env->NewStringUTF("ERROR_BIND");
    }
    ifaddrs* interfaces = nullptr;
    if (getifaddrs(&interfaces) == 0) {
        for (auto* it = interfaces; it; it = it->ifa_next) {
            if (!it->ifa_addr || it->ifa_addr->sa_family != AF_INET ||
                !(it->ifa_flags & IFF_UP) || !(it->ifa_flags & IFF_BROADCAST) || !it->ifa_broadaddr) continue;
            sockaddr_in target = *reinterpret_cast<sockaddr_in*>(it->ifa_broadaddr);
            target.sin_port = htons(kDiscoveryPort);
            sendSearch(fd, target);
        }
        freeifaddrs(interfaces);
    }
    sockaddr_in broadcast{}; broadcast.sin_family = AF_INET; broadcast.sin_port = htons(kDiscoveryPort);
    broadcast.sin_addr.s_addr = inet_addr("255.255.255.255");
    sendSearch(fd, broadcast);

    const auto start = std::chrono::steady_clock::now();
    while (std::chrono::steady_clock::now() - start < std::chrono::seconds(5)) {
        fd_set set; FD_ZERO(&set); FD_SET(fd, &set);
        timeval wait{0, 300000};
        const int ready = select(fd + 1, &set, nullptr, nullptr, &wait);
        if (ready <= 0) continue;
        char buffer[2048]{}; sockaddr_in sender{}; socklen_t length = sizeof(sender);
        const auto received = recvfrom(fd, buffer, sizeof(buffer) - 1, 0, reinterpret_cast<sockaddr*>(&sender), &length);
        if (received <= 0) continue;
        std::string name, id;
        if (!parse(std::string(buffer, static_cast<size_t>(received)), name, id)) continue;
        char ip[INET_ADDRSTRLEN]{};
        if (!inet_ntop(AF_INET, &sender.sin_addr, ip, sizeof(ip))) continue;
        close(fd);
        const std::string result = "FOUND\nIP=" + std::string(ip) + "\nNAME=" +
            (name.empty() ? "PlayStation 5" : name) + "\nHOST_ID=" + id;
        return env->NewStringUTF(result.c_str());
    }
    close(fd);
    return env->NewStringUTF("NO_CONSOLE_FOUND");
}
