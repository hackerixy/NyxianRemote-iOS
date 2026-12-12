#import "ChiakiBridge.h"
#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreImage/CoreImage.h>
#import <VideoToolbox/VideoToolbox.h>
#import <UIKit/UIKit.h>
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
#include <iomanip>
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
#include "../ChiakiEngine/ios/ChiakiWebSocketProvider.h"

#include "../ChiakiEngine/include/libchiaking/chiaki_ng.hpp"
#include "../ChiakiEngine/include/libchiaking/platform/default_factory.hpp"
#include "../ChiakiEngine/include/libchiaking/platform/crypto/openssl/provider.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/consoles/host.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/consoles/pairing.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/users/account_id.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/users/device_id.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/users/qr_sign_in.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/consoles/account_console.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/consoles/known_consoles.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/controllers/controller_state.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/controllers/seat_number.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/play/play.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/play/preferences.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/play/session.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/play/session_events.hpp"
#include "../ChiakiEngine/include/libchiaking/detail/play/access_code.hpp"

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
    nyxian::ChiakiWebSocketProvider websocket;
    PlatformProviders providers;
    DefaultPlatformFactory platform;

    std::optional<ChiakiNg> engine;
    std::string status;

    Runtime()
    : records(storagePath()),
      credentials(records),
      datacenters(records),
      providers{.crypto=&crypto, .http=&http, .websocket=&websocket},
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

        status = "Chiaki-ng ready. Secure HTTP, WebSocket and OpenSSL providers initialized.";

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

std::string unansweredReasonText(users::Unanswered::Reason reason) {
    switch (reason) {
        case users::Unanswered::Reason::signed_out: return "PSN account is signed out";
        case users::Unanswered::Reason::sign_in_expired: return "PSN sign-in expired; sign in again";
        case users::Unanswered::Reason::store_access_lapsed: return "PSN app access token expired or was refused";
        case users::Unanswered::Reason::remote_play_access_missing: return "PSN Remote Play access token could not be obtained";
        case users::Unanswered::Reason::cancelled: return "PSN request was cancelled";
        case users::Unanswered::Reason::rate_limited: return "PSN rate-limited the request";
        case users::Unanswered::Reason::unavailable: return "PSN service did not answer successfully";
        case users::Unanswered::Reason::rejected: return "PSN rejected the request";
        case users::Unanswered::Reason::malformed: return "PSN returned an unreadable response";
        case users::Unanswered::Reason::old_service_refused: return "PlayStation legacy service refused the request";
    }
    return "Unknown PSN account error";
}

std::string internetPairingStageText(InternetPairingStage stage) {
    switch (stage) {
        case InternetPairingStage::starting: return "starting";
        case InternetPairingStage::opening_session: return "opening PSN session";
        case InternetPairingStage::waking_console: return "waking console through PSN";
        case InternetPairingStage::connecting: return "connecting to console";
        case InternetPairingStage::pairing: return "exchanging pairing keys";
    }
    return "unknown stage";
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


// ============================================================
// Local Remote Play session, VideoToolbox decode and audio output
// ============================================================

namespace {

using namespace libchiaking;
using namespace libchiaking::play;
using namespace libchiaking::media;

std::vector<std::vector<std::uint8_t>> splitAnnexBNals(
    std::span<const std::byte> bytes
) {
    std::vector<std::vector<std::uint8_t>> result;
    auto isStart = [&](std::size_t i, std::size_t& prefix) {
        if (i + 3 <= bytes.size() &&
            bytes[i] == std::byte{0} &&
            bytes[i + 1] == std::byte{0} &&
            bytes[i + 2] == std::byte{1}) {
            prefix = 3;
            return true;
        }
        if (i + 4 <= bytes.size() &&
            bytes[i] == std::byte{0} &&
            bytes[i + 1] == std::byte{0} &&
            bytes[i + 2] == std::byte{0} &&
            bytes[i + 3] == std::byte{1}) {
            prefix = 4;
            return true;
        }
        return false;
    };

    std::size_t first = bytes.size();
    std::size_t prefix = 0;
    for (std::size_t i = 0; i < bytes.size(); ++i) {
        if (isStart(i, prefix)) {
            first = i;
            break;
        }
    }

    if (first == bytes.size()) {
        if (!bytes.empty()) {
            std::vector<std::uint8_t> nal;
            nal.reserve(bytes.size());
            for (auto b : bytes) nal.push_back(std::to_integer<std::uint8_t>(b));
            result.push_back(std::move(nal));
        }
        return result;
    }

    std::size_t cursor = first;
    while (cursor < bytes.size()) {
        std::size_t currentPrefix = 0;
        if (!isStart(cursor, currentPrefix)) {
            ++cursor;
            continue;
        }
        const std::size_t begin = cursor + currentPrefix;
        std::size_t end = bytes.size();
        for (std::size_t j = begin; j < bytes.size(); ++j) {
            std::size_t nextPrefix = 0;
            if (isStart(j, nextPrefix)) {
                end = j;
                break;
            }
        }
        if (end > begin) {
            std::vector<std::uint8_t> nal;
            nal.reserve(end - begin);
            for (std::size_t k = begin; k < end; ++k)
                nal.push_back(std::to_integer<std::uint8_t>(bytes[k]));
            while (!nal.empty() && nal.back() == 0) nal.pop_back();
            if (!nal.empty()) result.push_back(std::move(nal));
        }
        cursor = end;
    }
    return result;
}

class IOSMediaSink final : public MediaSink {
public:
    explicit IOSMediaSink(bool audioEnabled, std::uint32_t audioBufferMs)
        : audioEnabled_(audioEnabled), audioBufferMs_(audioBufferMs) {}

    ~IOSMediaSink() override {
        if (videoSession_) {
            VTDecompressionSessionWaitForAsynchronousFrames(videoSession_);
            VTDecompressionSessionInvalidate(videoSession_);
            CFRelease(videoSession_);
            videoSession_ = nullptr;
        }
        if (formatDescription_) {
            CFRelease(formatDescription_);
            formatDescription_ = nullptr;
        }
        if (latestPixelBuffer_) {
            CVPixelBufferRelease(latestPixelBuffer_);
            latestPixelBuffer_ = nullptr;
        }
        [audioPlayer_ stop];
        [audioEngine_ stop];
    }

    void setSession(const std::shared_ptr<Session>& session) {
        session_ = session;
    }

    void on_stream_description(const StreamDescription& description) override {
        if (!description.profiles.empty()) {
            const auto& profile = description.profiles.front();
            configureVideo(profile.header, profile.width, profile.height);
        }
        if (audioEnabled_) {
            configureAudio(description.audio, false);
        }
    }

    auto on_video(const VideoUnit& unit) -> VideoResult override {
        if (unit.hevc()) {
            return {VideoVerdict::format_failed, -1001};
        }

        if (unit.profile_changed()) {
            if (!configureVideo(unit.profile_header(), unit.width(), unit.height())) {
                return {VideoVerdict::format_failed, -1002};
            }
        }

        if (unit.frame().profile_header()) {
            return {VideoVerdict::accepted, 0};
        }

        if (!videoSession_ || !formatDescription_) {
            return {VideoVerdict::format_failed, -1003};
        }

        auto nals = splitAnnexBNals(unit.frame().bytes());
        if (nals.empty()) return {VideoVerdict::dropped, -1004};

        std::vector<std::uint8_t> avcc;
        for (const auto& nal : nals) {
            if (nal.size() > UINT32_MAX) return {VideoVerdict::dropped, -1005};
            const auto length = static_cast<std::uint32_t>(nal.size());
            avcc.push_back(static_cast<std::uint8_t>((length >> 24) & 0xff));
            avcc.push_back(static_cast<std::uint8_t>((length >> 16) & 0xff));
            avcc.push_back(static_cast<std::uint8_t>((length >> 8) & 0xff));
            avcc.push_back(static_cast<std::uint8_t>(length & 0xff));
            avcc.insert(avcc.end(), nal.begin(), nal.end());
        }

        CMBlockBufferRef block = nullptr;
        OSStatus status = CMBlockBufferCreateWithMemoryBlock(
            kCFAllocatorDefault, nullptr, avcc.size(), kCFAllocatorDefault,
            nullptr, 0, avcc.size(), 0, &block
        );
        if (status != noErr || !block) return {VideoVerdict::submit_failed, status};

        status = CMBlockBufferReplaceDataBytes(
            avcc.data(), block, 0, avcc.size()
        );
        if (status != noErr) {
            CFRelease(block);
            return {VideoVerdict::submit_failed, status};
        }

        const std::size_t sampleSize = avcc.size();
        CMSampleTimingInfo timing{};
        timing.duration = CMTimeMake(1, 60);
        timing.presentationTimeStamp = CMTimeMake(unit.frame().frame_index(), 60);
        timing.decodeTimeStamp = kCMTimeInvalid;

        CMSampleBufferRef sample = nullptr;
        status = CMSampleBufferCreateReady(
            kCFAllocatorDefault, block, formatDescription_, 1, 1, &timing,
            1, &sampleSize, &sample
        );
        CFRelease(block);
        if (status != noErr || !sample) return {VideoVerdict::submit_failed, status};

        VTDecodeInfoFlags flags = 0;
        status = VTDecompressionSessionDecodeFrame(
            videoSession_, sample, kVTDecodeFrame_EnableAsynchronousDecompression,
            nullptr, &flags
        );
        CFRelease(sample);

        if (status != noErr) return {VideoVerdict::recover, status};
        return {VideoVerdict::accepted, 0};
    }

    void on_video_gap() override {
        if (auto session = session_.lock()) session->request_keyframe();
    }

    auto on_audio(const libchiaking::media::AudioUnit& unit) -> AudioResult override {
        if (!audioEnabled_) return {AudioVerdict::accepted, 0};
        std::lock_guard lock(audioMutex_);

        if (unit.kind == libchiaking::media::AudioUnit::Kind::format || !audioConfigured_) {
            if (!configureAudio(unit.format, unit.raw_pcm)) {
                return {AudioVerdict::failed, -2001};
            }
            if (unit.kind == libchiaking::media::AudioUnit::Kind::format) {
                return {AudioVerdict::accepted, 0};
            }
        }

        if (!audioFormat_ || !audioPlayer_) return {AudioVerdict::accepted, 0};
        AVAudioPCMBuffer *buffer = nullptr;

        if (audioRawPCM_) {
            const std::size_t channels = audioChannels_;
            const std::size_t sampleCount = unit.bytes.size() / sizeof(std::int16_t);
            const std::size_t frames = channels ? sampleCount / channels : 0;
            if (frames == 0) return {AudioVerdict::accepted, 0};
            buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:audioFormat_
                                                   frameCapacity:static_cast<AVAudioFrameCount>(frames)];
            if (!buffer) return {AudioVerdict::failed, -2002};
            buffer.frameLength = static_cast<AVAudioFrameCount>(frames);
            auto output = buffer.floatChannelData;
            if (!output) return {AudioVerdict::failed, -2003};
            for (std::size_t frame = 0; frame < frames; ++frame) {
                for (std::size_t channel = 0; channel < channels; ++channel) {
                    const std::size_t index = (frame * channels + channel) * 2;
                    const std::uint16_t raw =
                        std::to_integer<std::uint8_t>(unit.bytes[index]) |
                        (static_cast<std::uint16_t>(std::to_integer<std::uint8_t>(unit.bytes[index + 1])) << 8);
                    output[channel][frame] = static_cast<float>(static_cast<std::int16_t>(raw)) / 32768.0F;
                }
            }
        } else {
            if (!audioConverter_ || !opusInputFormat_ || unit.bytes.empty()) {
                return {AudioVerdict::failed, -2004};
            }
            AVAudioCompressedBuffer *compressed = [[AVAudioCompressedBuffer alloc]
                initWithFormat:opusInputFormat_
                packetCapacity:1
                maximumPacketSize:static_cast<AVAudioPacketCount>(unit.bytes.size())];
            if (!compressed) return {AudioVerdict::failed, -2005};
            std::memcpy(compressed.data, unit.bytes.data(), unit.bytes.size());
            compressed.byteLength = static_cast<UInt32>(unit.bytes.size());
            compressed.packetCount = 1;
            if (compressed.packetDescriptions) {
                compressed.packetDescriptions[0].mStartOffset = 0;
                compressed.packetDescriptions[0].mVariableFramesInPacket = 0;
                compressed.packetDescriptions[0].mDataByteSize = static_cast<UInt32>(unit.bytes.size());
            }

            const AVAudioFrameCount capacity = static_cast<AVAudioFrameCount>(
                std::max<std::uint32_t>(audioFrameSize_ * 2, 5760)
            );
            buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:audioFormat_
                                                   frameCapacity:capacity];
            if (!buffer) return {AudioVerdict::failed, -2006};
            NSError *conversionError = nil;
            __block bool suppliedPacket = false;
            const AVAudioConverterOutputStatus conversionStatus =
                [audioConverter_ convertToBuffer:buffer
                                            error:&conversionError
                               withInputFromBlock:^AVAudioBuffer * _Nullable(
                                   AVAudioPacketCount,
                                   AVAudioConverterInputStatus *outStatus
                               ) {
                    if (suppliedPacket) {
                        *outStatus = AVAudioConverterInputStatus_NoDataNow;
                        return nil;
                    }
                    suppliedPacket = true;
                    *outStatus = AVAudioConverterInputStatus_HaveData;
                    return compressed;
                }];
            if (conversionStatus == AVAudioConverterOutputStatus_Error ||
                buffer.frameLength == 0) {
                return {AudioVerdict::failed, conversionError ? static_cast<int>(conversionError.code) : -2007};
            }
        }

        [audioPlayer_ scheduleBuffer:buffer completionHandler:nil];
        return {AudioVerdict::accepted, 0};
    }

    void on_feedback(const controllers::ControllerFeedback&) override {}

    auto copyPixelBuffer() -> CVPixelBufferRef {
        std::lock_guard lock(videoMutex_);
        if (!latestPixelBuffer_) return nullptr;
        return CVPixelBufferRetain(latestPixelBuffer_);
    }

private:
    static void outputCallback(
        void *decompressionOutputRefCon,
        void *,
        OSStatus status,
        VTDecodeInfoFlags,
        CVImageBufferRef imageBuffer,
        CMTime,
        CMTime
    ) {
        auto *self = static_cast<IOSMediaSink *>(decompressionOutputRefCon);
        if (!self || status != noErr || !imageBuffer) return;
        {
            std::lock_guard lock(self->videoMutex_);
            if (self->latestPixelBuffer_) CVPixelBufferRelease(self->latestPixelBuffer_);
            self->latestPixelBuffer_ = CVPixelBufferRetain(imageBuffer);
        }
        if (auto session = self->session_.lock()) session->video_presented();
    }

    bool configureVideo(
        std::span<const std::byte> header,
        std::uint32_t,
        std::uint32_t
    ) {
        if (header.empty()) return false;
        auto nals = splitAnnexBNals(header);
        const std::uint8_t *sps = nullptr;
        const std::uint8_t *pps = nullptr;
        std::size_t spsSize = 0, ppsSize = 0;
        for (const auto& nal : nals) {
            if (nal.empty()) continue;
            const std::uint8_t type = nal[0] & 0x1f;
            if (type == 7) { sps = nal.data(); spsSize = nal.size(); }
            if (type == 8) { pps = nal.data(); ppsSize = nal.size(); }
        }
        if (!sps || !pps) return false;

        const std::uint8_t *sets[] = {sps, pps};
        const std::size_t sizes[] = {spsSize, ppsSize};
        CMVideoFormatDescriptionRef newDescription = nullptr;
        OSStatus status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
            kCFAllocatorDefault, 2, sets, sizes, 4, &newDescription
        );
        if (status != noErr || !newDescription) return false;

        if (videoSession_) {
            VTDecompressionSessionWaitForAsynchronousFrames(videoSession_);
            VTDecompressionSessionInvalidate(videoSession_);
            CFRelease(videoSession_);
            videoSession_ = nullptr;
        }
        if (formatDescription_) CFRelease(formatDescription_);
        formatDescription_ = newDescription;

        VTDecompressionOutputCallbackRecord callback{&IOSMediaSink::outputCallback, this};
        NSDictionary *attributes = @{
            (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
            (id)kCVPixelBufferIOSurfacePropertiesKey: @{}
        };
        status = VTDecompressionSessionCreate(
            kCFAllocatorDefault, formatDescription_, nullptr,
            (__bridge CFDictionaryRef)attributes, &callback, &videoSession_
        );
        return status == noErr && videoSession_;
    }

    bool configureAudio(const AudioFormat& format, bool rawPCM) {
        const auto channels = static_cast<AVAudioChannelCount>(format.channels);
        const auto rate = static_cast<double>(format.rate);
        if (channels == 0 || rate <= 0 || format.frame_size == 0) return false;

        NSError *error = nil;
        AVAudioSession *session = AVAudioSession.sharedInstance;
        [session setCategory:AVAudioSessionCategoryPlayback
                        mode:AVAudioSessionModeDefault
                     options:AVAudioSessionCategoryOptionMixWithOthers
                       error:&error];
        const double bufferSeconds = std::clamp(audioBufferMs_, 5u, 100u) / 1000.0;
        [session setPreferredIOBufferDuration:bufferSeconds error:nil];
        [session setActive:YES error:nil];

        [audioPlayer_ stop];
        [audioEngine_ stop];
        audioEngine_ = [[AVAudioEngine alloc] init];
        audioPlayer_ = [[AVAudioPlayerNode alloc] init];
        audioFormat_ = [[AVAudioFormat alloc]
            initWithCommonFormat:AVAudioPCMFormatFloat32
            sampleRate:rate channels:channels interleaved:NO];
        if (!audioFormat_) return false;

        audioConverter_ = nil;
        opusInputFormat_ = nil;
        audioRawPCM_ = rawPCM;
        audioChannels_ = format.channels;
        audioFrameSize_ = format.frame_size;

        if (!rawPCM) {
            NSDictionary *settings = @{
                AVFormatIDKey: @(kAudioFormatOpus),
                AVSampleRateKey: @(rate),
                AVNumberOfChannelsKey: @(channels)
            };
            opusInputFormat_ = [[AVAudioFormat alloc] initWithSettings:settings];
            if (!opusInputFormat_) return false;
            audioConverter_ = [[AVAudioConverter alloc]
                initFromFormat:opusInputFormat_ toFormat:audioFormat_];
            if (!audioConverter_) return false;
        }

        [audioEngine_ attachNode:audioPlayer_];
        [audioEngine_ connect:audioPlayer_ to:audioEngine_.mainMixerNode format:audioFormat_];
        if (![audioEngine_ startAndReturnError:&error]) return false;
        [audioPlayer_ play];
        audioConfigured_ = true;
        return true;
    }

    bool audioEnabled_{};
    std::uint32_t audioBufferMs_{20};
    std::mutex videoMutex_;
    CVPixelBufferRef latestPixelBuffer_{};
    CMVideoFormatDescriptionRef formatDescription_{};
    VTDecompressionSessionRef videoSession_{};
    std::weak_ptr<Session> session_;

    std::mutex audioMutex_;
    __strong AVAudioEngine *audioEngine_{};
    __strong AVAudioPlayerNode *audioPlayer_{};
    __strong AVAudioFormat *audioFormat_{};
    __strong AVAudioFormat *opusInputFormat_{};
    __strong AVAudioConverter *audioConverter_{};
    bool audioConfigured_{};
    bool audioRawPCM_{};
    std::uint8_t audioChannels_{};
    std::uint32_t audioFrameSize_{};
};

struct StreamState;

class IOSSessionEvents final : public SessionEvents {
public:
    explicit IOSSessionEvents(StreamState& owner) : owner_(owner) {}
    void on_state(SessionState state) override;
    void on_ended(const Outcome&) override;
    void on_connect_progress(const ConnectProgress& progress) override;
    void on_seat_passcode_needed(controllers::SeatNumber seat, bool retry) override;
private:
    StreamState& owner_;
};

struct StreamState {
    std::mutex statusMutex;
    std::string status{"Preparing local Remote Play session…"};
    std::unique_ptr<IOSMediaSink> media;
    std::unique_ptr<IOSSessionEvents> events;
    std::shared_ptr<Session> session;
};

void IOSSessionEvents::on_state(SessionState state) {
    std::lock_guard lock(owner_.statusMutex);
    switch (state) {
        case SessionState::connecting: owner_.status = "Connecting to PS5…"; break;
        case SessionState::playing: owner_.status = "Streaming"; break;
        case SessionState::leaving: owner_.status = "Disconnecting…"; break;
        case SessionState::ended: owner_.status = "Session ended"; break;
    }
}

void IOSSessionEvents::on_ended(const Outcome&) {
    std::lock_guard lock(owner_.statusMutex);
    owner_.status = "Remote Play session ended";
}

void IOSSessionEvents::on_connect_progress(const ConnectProgress& progress) {
    std::lock_guard lock(owner_.statusMutex);
    if (progress.reconnecting) owner_.status = "Reconnecting to PS5…";
    else owner_.status = "Connecting to PS5 (attempt " + std::to_string(progress.attempt) + ")…";
}

void IOSSessionEvents::on_seat_passcode_needed(controllers::SeatNumber seat, bool retry) {
    std::lock_guard lock(owner_.statusMutex);
    owner_.status = "PLAYER_SEAT_PIN_REQUIRED:" + std::to_string(seat.index()) + (retry ? ":RETRY" : "");
}

std::mutex streamMutex;
std::unique_ptr<StreamState> activeStream;
thread_local std::string streamResultBuffer;

std::string currentStreamStatus() {
    std::lock_guard lock(streamMutex);
    if (!activeStream) return "Not connected";
    std::lock_guard statusLock(activeStream->statusMutex);
    return activeStream->status;
}

} // namespace

extern "C" const char *nyxian_start_local_stream(
    const char *base64_account_id,
    const char *hardware_id,
    std::uint32_t height,
    std::uint32_t fps,
    std::uint32_t bitrate_kbps,
    std::uint32_t audio_buffer_ms,
    std::uint8_t audio_enabled,
    std::uint8_t reconnect,
    std::uint8_t over_internet
) {
    std::lock_guard lock(streamMutex);

    if (activeStream && activeStream->session &&
        activeStream->session->state() != SessionState::ended) {
        streamResultBuffer = "{\"success\":false,\"message\":\"A Remote Play session is already active.\"}";
        return streamResultBuffer.c_str();
    }

    if (!base64_account_id || !hardware_id) {
        streamResultBuffer = "{\"success\":false,\"message\":\"Missing saved PSN account or console identity. Pair the PS5 again.\"}";
        return streamResultBuffer.c_str();
    }

    Runtime *runtime = getRuntime();
    if (!runtime->engine) {
        streamResultBuffer = "{\"success\":false,\"message\":\"Chiaki-ng engine is not ready.\"}";
        return streamResultBuffer.c_str();
    }

    auto account = AccountId::from_base64(base64_account_id);
    auto hardware = HardwareId::parse(hardware_id);
    if (!account || !hardware) {
        streamResultBuffer = "{\"success\":false,\"message\":\"Saved account or hardware ID is invalid. Pair the console again.\"}";
        return streamResultBuffer.c_str();
    }

    auto user = runtime->engine->users().find(*account);
    auto console = runtime->engine->consoles().find(*hardware);
    if (!user || !console) {
        streamResultBuffer = "{\"success\":false,\"message\":\"The paired PS5 or local account was not restored. Re-pair the console and try again.\"}";
        return streamResultBuffer.c_str();
    }
    if (!console->is_paired_with(*user)) {
        streamResultBuffer = "{\"success\":false,\"message\":\"This PSN account is not paired with the selected PS5.\"}";
        return streamResultBuffer.c_str();
    }
    if (!PictureRequest::create(height, fps, bitrate_kbps, VideoCodec::h264)) {
        streamResultBuffer = "{\"success\":false,\"message\":\"Invalid stream settings. Choose a supported resolution, 30/60 FPS and 2–100 Mbps.\"}";
        return streamResultBuffer.c_str();
    }

    Preferences preferences;
    preferences.picture = *PictureRequest::create(height, fps, bitrate_kbps, VideoCodec::h264);
    preferences.reconnect_after_drop = reconnect != 0;

    auto next = std::make_unique<StreamState>();
    next->media = std::make_unique<IOSMediaSink>(audio_enabled != 0, audio_buffer_ms);
    next->events = std::make_unique<IOSSessionEvents>(*next);

    auto started = over_internet
        ? runtime->engine->play().start_over_internet(
              user, console, preferences, *next->media, *next->events)
        : runtime->engine->play().start_on_console(
              user, console, preferences, *next->media, *next->events);
    if (!started) {
        streamResultBuffer =
            "{\"success\":false,\"message\":\"Chiaki-ng refused to start the local session (reason " +
            std::to_string(static_cast<unsigned>(started.error().kind())) +
            "). Check the pairing, PS5 Remote Play setting and local network.\"}";
        return streamResultBuffer.c_str();
    }

    next->session = *started;
    next->media->setSession(next->session);
    {
        std::lock_guard statusLock(next->statusMutex);
        next->status = "Connecting to " + console->name() + "…";
    }
    activeStream = std::move(next);
    streamResultBuffer = over_internet
        ? "{\"success\":true,\"message\":\"Internet Remote Play session started. Waiting for the PS5 stream…\"}"
        : "{\"success\":true,\"message\":\"Local Remote Play session started. Waiting for the PS5 stream…\"}";
    return streamResultBuffer.c_str();
}

extern "C" const char *nyxian_stream_status(void) {
    streamResultBuffer = currentStreamStatus();
    return streamResultBuffer.c_str();
}

extern "C" const char *nyxian_stream_statistics(void) {
    std::lock_guard lock(streamMutex);
    if (!activeStream || !activeStream->session || !activeStream->media) {
        streamResultBuffer = "{\"rtt_ms\":0,\"speed_mbps\":0,\"fps\":0,\"loss_percent\":0}";
        return streamResultBuffer.c_str();
    }

    const auto snapshot = activeStream->session->statistics();
    const auto now = std::chrono::steady_clock::now();
    static const void *previousSession = nullptr;
    static std::uint64_t previousFrames = 0;
    static std::uint64_t previousBytes = 0;
    static std::chrono::steady_clock::time_point previousTime = now;

    if (previousSession != activeStream->session.get()) {
        previousSession = activeStream->session.get();
        previousFrames = snapshot.video.units;
        previousBytes = snapshot.video.bytes;
        previousTime = now;
    }

    const double elapsed = std::max(0.001, std::chrono::duration<double>(now - previousTime).count());
    const double measuredFPS = static_cast<double>(snapshot.video.units - previousFrames) / elapsed;
    const double measuredMbps = static_cast<double>(snapshot.video.bytes - previousBytes) * 8.0 / elapsed / 1000000.0;
    previousFrames = snapshot.video.units;
    previousBytes = snapshot.video.bytes;
    previousTime = now;

    double rttMs = 0.0;
    if (snapshot.link.round_trip.present) {
        rttMs = static_cast<double>(snapshot.link.round_trip.smoothed_us) / 1000.0;
    } else if (snapshot.link.server.present) {
        rttMs = static_cast<double>(snapshot.link.server.round_trip_ms);
    }

    double speedMbps = measuredMbps;
    if (snapshot.link.video_metrics.present && snapshot.link.video_metrics.throughput_bps > 0) {
        speedMbps = static_cast<double>(snapshot.link.video_metrics.throughput_bps) / 1000000.0;
    }

    double lossPercent = 0.0;
    bool lossAvailable = false;
    if (snapshot.link.reception.present) {
        lossPercent = snapshot.link.reception.loss_ratio * 100.0;
        lossAvailable = true;
    } else if (snapshot.link.video_metrics.present) {
        lossPercent = snapshot.link.video_metrics.loss_ratio * 100.0;
        lossAvailable = true;
    }

    CVPixelBufferRef pixelBuffer = activeStream->media->copyPixelBuffer();
    std::uint32_t width = 0;
    std::uint32_t height = 0;
    if (pixelBuffer) {
        width = static_cast<std::uint32_t>(CVPixelBufferGetWidth(pixelBuffer));
        height = static_cast<std::uint32_t>(CVPixelBufferGetHeight(pixelBuffer));
        CVPixelBufferRelease(pixelBuffer);
    } else if (snapshot.link.server.present) {
        width = snapshot.link.server.width;
        height = snapshot.link.server.height;
    }

    std::ostringstream out;
    out << std::fixed << std::setprecision(2)
        << "{\"rtt_ms\":" << rttMs
        << ",\"speed_mbps\":" << speedMbps
        << ",\"fps\":" << measuredFPS
        << ",\"loss_percent\":";
    if (lossAvailable) out << lossPercent;
    else out << -1;
    out << ",\"width\":" << width << ",\"height\":" << height << "}";
    streamResultBuffer = out.str();
    return streamResultBuffer.c_str();
}


extern "C" void nyxian_stop_stream(void) {
    std::shared_ptr<Session> session;
    {
        std::lock_guard lock(streamMutex);
        if (!activeStream || !activeStream->session) return;
        session = activeStream->session;
        session->leave();
    }

    session->wait_until_ended();

    std::lock_guard lock(streamMutex);
    if (activeStream && activeStream->session == session) activeStream.reset();
}

extern "C" UIImage *nyxian_copy_latest_frame_image(void) {
    @autoreleasepool {
        CVPixelBufferRef pixelBuffer = nullptr;
        {
            std::lock_guard lock(streamMutex);
            if (activeStream && activeStream->media) {
                pixelBuffer = activeStream->media->copyPixelBuffer();
            }
        }
        if (!pixelBuffer) return nil;

        CIImage *ciImage = [CIImage imageWithCVPixelBuffer:pixelBuffer];
        static CIContext *context = [[CIContext alloc] init];
        CGImageRef cgImage = [context createCGImage:ciImage fromRect:ciImage.extent];
        CVPixelBufferRelease(pixelBuffer);
        if (!cgImage) return nil;
        UIImage *image = [UIImage imageWithCGImage:cgImage];
        CGImageRelease(cgImage);
        return image;
    }
}

extern "C" void nyxian_send_controller_state(
    std::uint32_t buttons,
    std::uint8_t l2,
    std::uint8_t r2,
    std::int16_t left_x,
    std::int16_t left_y,
    std::int16_t right_x,
    std::int16_t right_y
) {
    std::lock_guard lock(streamMutex);
    if (!activeStream || !activeStream->session) return;

    controllers::ControllerState state;
    state.buttons = buttons & controllers::ControllerState::button_mask;
    state.l2 = l2;
    state.r2 = r2;
    state.left_x = left_x;
    state.left_y = left_y;
    state.right_x = right_x;
    state.right_y = right_y;
    (void)activeStream->session->controllers().send(
        controllers::SeatNumber::first(), state
    );
}


extern "C" const char *nyxian_add_player_seat(const char *account_id_decimal) {
    std::lock_guard lock(streamMutex);
    if (!activeStream || !activeStream->session) {
        streamResultBuffer = "No active Remote Play session.";
        return streamResultBuffer.c_str();
    }
    if (!account_id_decimal) {
        streamResultBuffer = "Enter the second PSN account ID.";
        return streamResultBuffer.c_str();
    }
    auto account = AccountId::parse(account_id_decimal);
    auto seat = controllers::SeatNumber::create(1);
    if (!account || !seat) {
        streamResultBuffer = "The second PSN account ID is invalid.";
        return streamResultBuffer.c_str();
    }
    auto queued = activeStream->session->seats().add_player(
        *seat, controllers::ControllerKind::dualsense, *account
    );
    if (!queued) {
        streamResultBuffer = "Could not request Player 2 seat (Chiaki input refusal).";
        return streamResultBuffer.c_str();
    }
    streamResultBuffer = "Player 2 join requested. Follow the PS5 passcode prompt if shown.";
    return streamResultBuffer.c_str();
}

extern "C" const char *nyxian_enter_seat_passcode(std::uint8_t seat_index, const char *passcode) {
    std::lock_guard lock(streamMutex);
    if (!activeStream || !activeStream->session || !passcode) {
        streamResultBuffer = "No active session or passcode.";
        return streamResultBuffer.c_str();
    }
    auto seat = controllers::SeatNumber::create(seat_index);
    auto code = AccessCode::parse(passcode);
    if (!seat || !code) {
        streamResultBuffer = "Enter exactly four digits.";
        return streamResultBuffer.c_str();
    }
    auto queued = activeStream->session->seats().enter_passcode(*seat, std::move(*code));
    streamResultBuffer = queued ? "Player 2 passcode submitted." : "The PS5 rejected the passcode request.";
    return streamResultBuffer.c_str();
}

extern "C" void nyxian_send_controller_state_for_seat(
    std::uint8_t seat_index, std::uint32_t buttons, std::uint8_t l2, std::uint8_t r2,
    std::int16_t left_x, std::int16_t left_y, std::int16_t right_x, std::int16_t right_y
) {
    std::lock_guard lock(streamMutex);
    if (!activeStream || !activeStream->session) return;
    auto seat = controllers::SeatNumber::create(seat_index);
    if (!seat) return;
    controllers::ControllerState state;
    state.buttons = buttons & controllers::ControllerState::button_mask;
    state.l2 = l2; state.r2 = r2;
    state.left_x = left_x; state.left_y = left_y;
    state.right_x = right_x; state.right_y = right_y;
    (void)activeStream->session->controllers().send(*seat, state);
}


extern "C" int nyxian_is_player2_seat_ready(void) {
    std::lock_guard lock(streamMutex);
    if (!activeStream || !activeStream->session) return 0;
    auto seat = controllers::SeatNumber::create(1);
    if (!seat) return 0;
    return activeStream->session->seats().seat(*seat).state() == play::SeatState::playing ? 1 : 0;
}


// ============================================================
// Password-free PSN QR sign-in + PS5 Remote Play pairing
// ============================================================

namespace {
std::mutex psnPairMutex;
std::string psnPairState = R"json({"state":"idle","message":"Ready to sign in with PlayStation Network."})json";

void setPsnPairState(const std::string& state, const std::string& message,
                     const std::string& qrURL = {}, const std::string& userCode = {},
                     std::uint64_t elapsedSeconds = 0, std::uint32_t attempt = 0) {
    @autoreleasepool {
        NSMutableDictionary *payload = [@{
            @"state": [NSString stringWithUTF8String:state.c_str()] ?: @"working",
            @"message": [NSString stringWithUTF8String:message.c_str()] ?: @""
        } mutableCopy];
        if (!qrURL.empty()) payload[@"qrURL"] = [NSString stringWithUTF8String:qrURL.c_str()] ?: @"";
        if (!userCode.empty()) payload[@"userCode"] = [NSString stringWithUTF8String:userCode.c_str()] ?: @"";
        if (elapsedSeconds > 0) payload[@"elapsedSeconds"] = @(elapsedSeconds);
        if (attempt > 0) payload[@"attempt"] = @(attempt);
        NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
        NSString *json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"{}";
        std::lock_guard lock(psnPairMutex);
        psnPairState = json.UTF8String ?: "{}";
    }
}

std::string signInFailureText(users::SignInErrorKind kind) {
    switch (kind) {
        case users::SignInErrorKind::invalid_request: return "The sign-in request was invalid.";
        case users::SignInErrorKind::cancelled: return "The sign-in was cancelled.";
        case users::SignInErrorKind::transport: return "The iPhone could not complete a network request to PlayStation Network. Check internet access, DNS, VPN and PSN availability.";
        case users::SignInErrorKind::rejected: return "PlayStation Network rejected the sign-in exchange. The approval may have expired or been refused.";
        case users::SignInErrorKind::rate_limited: return "PlayStation Network is rate-limiting sign-in. Wait a few minutes and retry.";
        case users::SignInErrorKind::unavailable: return "PlayStation Network returned an unexpected response.";
        case users::SignInErrorKind::malformed: return "The PlayStation sign-in response could not be parsed.";
        case users::SignInErrorKind::declined: return "Sign-in was declined on the approving device.";
        case users::SignInErrorKind::verification_required: return "PlayStation requires additional account verification. Complete verification in the official PlayStation sign-in page, then retry.";
        case users::SignInErrorKind::expired: return "All sign-in QR codes expired before approval. Start a new sign-in and approve promptly.";
        case users::SignInErrorKind::layout_changed: return "PlayStation changed its hosted sign-in page, so Nyxian could not read the sign-in registration. The sign-in integration needs an update.";
    }
    return "An unknown PlayStation sign-in error occurred.";
}

class IOSInternetPairingWatcher final : public PairingWatcher {
public:
    void on_stage(InternetPairingStage stage) override {
        switch (stage) {
            case InternetPairingStage::starting:
                setPsnPairState("pairing", "Starting secure PS5 pairing…");
                break;
            case InternetPairingStage::opening_session:
                setPsnPairState("opening_session", "Opening a secure PlayStation Network session…");
                break;
            case InternetPairingStage::waking_console:
                setPsnPairState("waking_console", "Waking your PS5 through PlayStation Network…");
                break;
            case InternetPairingStage::connecting:
                setPsnPairState("connecting", "Connecting to your PS5…");
                break;
            case InternetPairingStage::pairing:
                setPsnPairState("registering", "Registering this iPhone and exchanging secure pairing keys…");
                break;
        }
    }

    void on_progress(const PairingProgress& progress) override {
        const auto elapsed = static_cast<std::uint64_t>(
            std::chrono::duration_cast<std::chrono::seconds>(progress.elapsed).count());
        std::string message;
        std::string state = "pairing";
        switch (progress.step) {
            case PairingStep::starting:
                message = "Starting PS5 pairing…";
                break;
            case PairingStep::opening_account_session:
                state = "opening_session";
                message = "Opening your PlayStation Network session…";
                break;
            case PairingStep::waking_console:
                state = "waking_console";
                message = "Waking your PS5…";
                break;
            case PairingStep::reaching_console:
                state = "connecting";
                message = "Connecting to your PS5…";
                break;
            case PairingStep::sending_request:
                state = "registering";
                message = "Registering this iPhone with your PS5…";
                break;
            case PairingStep::waiting_for_answer:
                state = "registering";
                message = "Waiting for your PS5 to accept the registration…";
                break;
            case PairingStep::saving:
                state = "saving";
                message = "PS5 accepted. Saving your secure pairing keys…";
                break;
        }
        setPsnPairState(state, message, {}, {}, elapsed, progress.attempt);
    }
};

std::string accountBase64(AccountId account) {
    const auto bytes = account.bytes();
    NSData *data = [NSData dataWithBytes:bytes.data() length:bytes.size()];
    return [[data base64EncodedStringWithOptions:0] UTF8String] ?: "";
}
}

extern "C" void nyxian_reset_psn_pair_status(void) {
    setPsnPairState("preparing", "Preparing secure PlayStation Network sign-in…");
}

extern "C" const char *nyxian_psn_pair_status(void) {
    thread_local std::string snapshot;
    {
        std::lock_guard lock(psnPairMutex);
        snapshot = psnPairState;
    }
    return snapshot.c_str();
}

// Runs on a worker thread. The observer publishes the PSN approval QR and
// six-digit confirmation code while the user completes sign-in on another device.
extern "C" const char *nyxian_pair_ps5_via_psn(void) {
    Runtime *r = getRuntime();
    if (!r->engine) {
        setPsnPairState("failed", r->status);
        return nyxian_psn_pair_status();
    }

    setPsnPairState("preparing", "Preparing secure PlayStation Network sign-in…");
    auto device = users::DeviceId::generate(r->platform.random());
    if (!device) {
        setPsnPairState("failed", "Could not create a secure sign-in device identity.");
        return nyxian_psn_pair_status();
    }

    const std::string correlation = [[[NSUUID UUID] UUIDString] UTF8String] ?: "";
    users::QrSignInOptions options;
    options.device_name("Nyxian Remote");
    auto signedIn = r->engine->users().sign_in_with_qr(
        *device, correlation, platform::StopToken{},
        [](const users::QrSignInState& state) {
            switch (state.step()) {
                case users::QrSignInStep::preparing:
                    setPsnPairState("preparing", "Requesting a PlayStation sign-in QR code…", {}, {}, 0, state.attempt());
                    break;
                case users::QrSignInStep::awaiting_approval:
                    setPsnPairState("awaiting_approval",
                        "Scan this QR code or open the approval link, then enter the displayed code.",
                        std::string(state.approval_url()), std::string(state.user_code()), 0, state.attempt());
                    break;
                case users::QrSignInStep::signing_in:
                    setPsnPairState("signing_in", "Approval received. Signing in securely…", {}, {}, 0, state.attempt());
                    break;
                case users::QrSignInStep::signed_in:
                    setPsnPairState("signed_in", "PlayStation Network sign-in successful. Finding your PS5…", {}, {}, 0, state.attempt());
                    break;
                case users::QrSignInStep::failed:
                    // Keep the UI polling until sign_in_with_qr returns its
                    // SignInError, which carries the actionable failure reason.
                    setPsnPairState("diagnosing", "PlayStation sign-in did not complete. Checking the exact failure reason…");
                    break;
            }
        }, options
    );

    if (!signedIn) {
        const auto& error = signedIn.error();
        std::string reason = "PlayStation QR sign-in failed: " + signInFailureText(error.kind());
        if (!error.step().empty()) reason += " Failed during: " + std::string(error.step()) + ".";
        reason += " Detail: " + std::string(error.cause()) + " [" + std::string(error.name());
        if (error.http_status() != 0) reason += ", HTTP " + std::to_string(error.http_status());
        reason += "].";
        setPsnPairState("failed", reason);
        return nyxian_psn_pair_status();
    }

    auto user = *signedIn;
    auto account = user->account_id();
    setPsnPairState("listing", "Signed in. Checking PS5 consoles registered to this PSN account…");

    auto accountConsoles = r->engine->consoles().consoles_on_account(
        *user, Generation::ps5, platform::StopToken{}
    );
    if (!accountConsoles) {
        const auto& failure = accountConsoles.error();
        std::string reason = "PSN sign-in succeeded, but PS5 account lookup failed: " +
            unansweredReasonText(failure.reason);
        if (failure.http_status != 0) reason += " (HTTP " + std::to_string(failure.http_status) + ")";
        reason += ".";
        setPsnPairState("failed", reason);
        return nyxian_psn_pair_status();
    }

    auto selected = std::find_if(accountConsoles->begin(), accountConsoles->end(),
        [](const AccountConsole& console) { return console.remote_play_enabled(); });
    if (selected == accountConsoles->end()) {
        setPsnPairState("failed", accountConsoles->empty()
            ? "No PS5 is registered to this PSN account."
            : "No PS5 with Remote Play enabled was found. Enable Remote Play on your console.");
        return nyxian_psn_pair_status();
    }

    setPsnPairState("pairing", "PSN sign-in succeeded. Starting PS5 pairing…");
    IOSInternetPairingWatcher pairingWatcher;
    auto paired = r->engine->consoles().pair_over_the_internet(
        *user, *selected, &pairingWatcher, platform::StopToken{}
    );
    if (!paired) {
        const auto& failure = paired.error();
        std::string reason = "PSN sign-in and console discovery succeeded, but internet pairing failed: " +
            pairingReasonText(failure.reason);
        if (failure.internet_stage) reason += " Stage: " + internetPairingStageText(*failure.internet_stage) + ".";
        if (failure.http_status) reason += " HTTP " + std::to_string(*failure.http_status) + ".";
        if (failure.ps_reason) reason += " PlayStation reason " + std::to_string(*failure.ps_reason) + ".";
        if (failure.unanswered) {
            reason += " PSN detail: " + unansweredReasonText(failure.unanswered->reason);
            if (failure.unanswered->http_status != 0)
                reason += " (HTTP " + std::to_string(failure.unanswered->http_status) + ")";
            reason += ".";
        }
        setPsnPairState("failed", reason);
        return nyxian_psn_pair_status();
    }

    auto console = *paired;
    const std::string name = console->name();
    const std::string hardware = console->hardware_id().text();
    const std::string account64 = accountBase64(account);
    @autoreleasepool {
        NSDictionary *payload = @{
            @"state": @"success",
            @"message": @"PS5 paired through PlayStation Network. No console registration PIN was required.",
            @"consoleName": [NSString stringWithUTF8String:name.c_str()] ?: @"PlayStation 5",
            @"hardwareID": [NSString stringWithUTF8String:hardware.c_str()] ?: @"",
            @"accountID": [NSString stringWithUTF8String:account64.c_str()] ?: @""
        };
        NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:nil];
        NSString *json = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"{}";
        {
            std::lock_guard lock(psnPairMutex);
            psnPairState = json.UTF8String ?: "{}";
        }
    }
    return nyxian_psn_pair_status();
}
