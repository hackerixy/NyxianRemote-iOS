#import "ChiakiWebSocketProvider.h"
#import <Foundation/Foundation.h>

// Some SDK header variants omit the NSURLSession WebSocket factory declaration
// even though the iOS runtime provides it (iOS 13+). Declare the public API
// locally so Objective-C++ can compile against those SDK variants.
@interface NSURLSession (NyxianWebSocketFactory)
- (NSURLSessionWebSocketTask *)webSocketTaskWithRequest:(NSURLRequest *)request
                                              protocols:(NSArray<NSString *> *)protocols;
@end

#include <atomic>
#include <chrono>
#include <cstddef>
#include <memory>
#include <span>
#include <string>

using namespace libchiaking;
using namespace libchiaking::platform;

@interface ChiakiWebSocketTaskDelegate : NSObject <NSURLSessionWebSocketDelegate, NSURLSessionTaskDelegate>
@property(nonatomic) dispatch_semaphore_t opened;
@property(nonatomic, strong) NSError *connectError;
@property(nonatomic) BOOL didOpen;
@end

@implementation ChiakiWebSocketTaskDelegate
- (void)URLSession:(NSURLSession *)session
    webSocketTask:(NSURLSessionWebSocketTask *)webSocketTask
    didOpenWithProtocol:(NSString *)protocol {
    self.didOpen = YES;
    dispatch_semaphore_signal(self.opened);
}
- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
    didCompleteWithError:(NSError *)error {
    if (error) self.connectError = error;
    dispatch_semaphore_signal(self.opened);
}
@end

namespace {

NSString *wsString(std::string_view value) {
    return [[NSString alloc] initWithBytes:value.data()
                                    length:value.size()
                                  encoding:NSUTF8StringEncoding];
}

WebSocketError mapWSError(NSError *error) {
    if (!error) return WebSocketError::backend_failure;
    if (error.code == NSURLErrorCancelled) return WebSocketError::cancelled;
    if (error.code == NSURLErrorTimedOut) return WebSocketError::timed_out;
    if (error.code == NSURLErrorServerCertificateUntrusted ||
        error.code == NSURLErrorServerCertificateHasBadDate ||
        error.code == NSURLErrorServerCertificateHasUnknownRoot ||
        error.code == NSURLErrorServerCertificateNotYetValid)
        return WebSocketError::tls_trust_failed;
    if (error.code == NSURLErrorCannotFindHost ||
        error.code == NSURLErrorCannotConnectToHost ||
        error.code == NSURLErrorDNSLookupFailed ||
        error.code == NSURLErrorNetworkConnectionLost ||
        error.code == NSURLErrorNotConnectedToInternet)
        return WebSocketError::disconnected;
    return WebSocketError::backend_failure;
}

struct ReceiveResult {
    NSURLSessionWebSocketMessage *message = nil;
    NSError *error = nil;
};

class AppleWebSocketConnection final : public WebSocketConnection {
public:
    AppleWebSocketConnection(NSURLSession *session,
                             NSURLSessionWebSocketTask *task,
                             std::size_t maximumBytes,
                             std::chrono::milliseconds pingInterval,
                             std::chrono::milliseconds pongTimeout,
                             bool pingImmediately,
                             WebSocketCloseMode closeMode)
        : session_(session), task_(task), maximumBytes_(maximumBytes),
          pingInterval_(pingInterval), pongTimeout_(pongTimeout),
          closeMode_(closeMode) {
        lastPing_ = std::chrono::steady_clock::now();
        if (pingImmediately && pingInterval_.count() > 0)
            lastPing_ -= pingInterval_;
    }

    ~AppleWebSocketConnection() override {
        (void)close();
    }

    auto receive(const StopToken& stopToken)
        -> Expected<WebSocketMessage, WebSocketError> override {
        if (closed_.load()) return unexpected(WebSocketError::disconnected);
        if (stopToken.stop_requested()) return unexpected(WebSocketError::cancelled);

        const auto now = std::chrono::steady_clock::now();
        if (pingInterval_.count() > 0 &&
            now - lastPing_ >= pingInterval_) {
            sendKeepalivePing();
            lastPing_ = now;
            pingStarted_ = now;
        }
        if (pingPending_.load() && pongTimeout_.count() > 0 &&
            now - pingStarted_ >= pongTimeout_) {
            closed_.store(true);
            [task_ cancel];
            return unexpected(WebSocketError::timed_out);
        }
        if (pingFailed_.load()) {
            closed_.store(true);
            return unexpected(WebSocketError::disconnected);
        }

        dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
        __block ReceiveResult result;
        [task_ receiveMessageWithCompletionHandler:
            ^(NSURLSessionWebSocketMessage *message, NSError *error) {
                result.message = message;
                result.error = error;
                dispatch_semaphore_signal(semaphore);
            }];

        while (true) {
            if (stopToken.stop_requested())
                return unexpected(WebSocketError::cancelled);

            const long waitResult = dispatch_semaphore_wait(
                semaphore,
                dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC));
            if (waitResult == 0) break;

            const auto tick = std::chrono::steady_clock::now();
            if (pingInterval_.count() > 0 &&
                tick - lastPing_ >= pingInterval_) {
                sendKeepalivePing();
                lastPing_ = tick;
                pingStarted_ = tick;
            }
            if (pingPending_.load() && pongTimeout_.count() > 0 &&
                tick - pingStarted_ >= pongTimeout_) {
                [task_ cancel];
                closed_.store(true);
                return unexpected(WebSocketError::timed_out);
            }
            if (pingFailed_.load() || closed_.load())
                return unexpected(WebSocketError::disconnected);
        }

        if (result.error) return unexpected(mapWSError(result.error));
        if (!result.message) return unexpected(WebSocketError::disconnected);

        NSData *data = nil;
        WebSocketMessageType type = WebSocketMessageType::binary;
        if (result.message.type == NSURLSessionWebSocketMessageTypeData) {
            data = result.message.data;
        } else {
            type = WebSocketMessageType::text;
            NSString *text = result.message.string ?: @"";
            NSData *encoded = [text dataUsingEncoding:NSUTF8StringEncoding];
            data = encoded ?: [NSData data];
        }

        if (maximumBytes_ > 0 && data.length > maximumBytes_)
            return unexpected(WebSocketError::message_too_large);

        const auto *bytes = static_cast<const std::byte *>(data.bytes);
        auto payload = SecretBytes::from_bytes(
            std::span<const std::byte>(bytes, data.length));
        if (!payload) return unexpected(WebSocketError::backend_failure);

        return WebSocketMessage{type, std::move(*payload)};
    }

    auto close() -> Expected<void, WebSocketError> override {
        if (closed_.exchange(true)) return {};
        if (closeMode_ == WebSocketCloseMode::protocol_close) {
            [task_ cancelWithCloseCode:NSURLSessionWebSocketCloseCodeNormalClosure
                                reason:nil];
        } else {
            [task_ cancel];
        }
        [session_ invalidateAndCancel];
        return {};
    }

    void interrupt_receive() noexcept override {
        // receive() polls its stop token at 50 ms intervals.
    }

private:
    void sendKeepalivePing() {
        if (pingPending_.exchange(true)) return;
        [task_ sendPingWithPongReceiveHandler:^(NSError *error) {
            if (error) pingFailed_.store(true);
            pingPending_.store(false);
        }];
    }

    __strong NSURLSession *session_;
    __strong NSURLSessionWebSocketTask *task_;
    std::size_t maximumBytes_{0};
    std::chrono::milliseconds pingInterval_{0};
    std::chrono::milliseconds pongTimeout_{0};
    WebSocketCloseMode closeMode_;
    std::atomic<bool> closed_{false};
    std::atomic<bool> pingPending_{false};
    std::atomic<bool> pingFailed_{false};
    std::chrono::steady_clock::time_point lastPing_;
    std::chrono::steady_clock::time_point pingStarted_;
};

} // namespace

auto nyxian::ChiakiWebSocketProvider::connect(
    const WebSocketRequest& request,
    const StopToken& stopToken
) -> Expected<std::unique_ptr<WebSocketConnection>, WebSocketError> {
    @autoreleasepool {
        if (stopToken.stop_requested())
            return unexpected(WebSocketError::cancelled);

        const auto urlText = request.url.view();
        NSString *urlString = wsString(urlText);
        NSURL *url = urlString ? [NSURL URLWithString:urlString] : nil;
        NSString *scheme = url.scheme.lowercaseString;
        if (!url || !scheme ||
            !([scheme isEqualToString:@"ws"] || [scheme isEqualToString:@"wss"]))
            return unexpected(WebSocketError::invalid_url);

        const auto& tls = request.tls_configuration;
        if (tls.trust_mode != TlsTrustMode::system)
            return unexpected(WebSocketError::tls_trust_failed);
        if (tls.proxy_policy == HttpProxyPolicy::explicit_proxy)
            return unexpected(WebSocketError::proxy_failed);

        if (request.connect_timeout.count() < 0 ||
            request.ping_interval.count() < 0 ||
            request.pong_timeout.count() < 0)
            return unexpected(WebSocketError::backend_failure);

        NSMutableURLRequest *nativeRequest = [NSMutableURLRequest requestWithURL:url];
        if (request.connect_timeout.count() > 0)
            nativeRequest.timeoutInterval = request.connect_timeout.count() / 1000.0;

        for (const auto& header : request.headers) {
            NSString *name = wsString(header.name);
            NSString *value = wsString(header.value.view());
            if (!name || !value ||
                [value containsString:@"\r"] || [value containsString:@"\n"])
                return unexpected(WebSocketError::protocol_error);
            [nativeRequest addValue:value forHTTPHeaderField:name];
        }

        NSArray<NSString *> *protocols = @[];
        if (!request.subprotocol.empty()) {
            NSString *protocol = wsString(request.subprotocol);
            if (!protocol) return unexpected(WebSocketError::protocol_error);
            protocols = @[protocol];
        }

        NSURLSessionConfiguration *configuration =
            [NSURLSessionConfiguration ephemeralSessionConfiguration];
        configuration.URLCache = nil;
        configuration.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        ChiakiWebSocketTaskDelegate *delegate = [ChiakiWebSocketTaskDelegate new];
        delegate.opened = dispatch_semaphore_create(0);
        NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration
                                                              delegate:delegate
                                                         delegateQueue:nil];
        NSURLSessionWebSocketTask *task =
            [session webSocketTaskWithRequest:nativeRequest protocols:protocols];
        [task resume];

        const auto deadline = request.connect_timeout.count() > 0
            ? std::chrono::steady_clock::now() + request.connect_timeout
            : std::chrono::steady_clock::now() + std::chrono::seconds(30);

        while (!delegate.didOpen && !delegate.connectError) {
            if (stopToken.stop_requested()) {
                [task cancel];
                [session invalidateAndCancel];
                return unexpected(WebSocketError::cancelled);
            }
            if (std::chrono::steady_clock::now() >= deadline) {
                [task cancel];
                [session invalidateAndCancel];
                return unexpected(WebSocketError::timed_out);
            }
            dispatch_semaphore_wait(delegate.opened,
                dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC));
        }

        if (delegate.connectError) {
            WebSocketError error = mapWSError(delegate.connectError);
            [session invalidateAndCancel];
            return unexpected(error);
        }

        return std::unique_ptr<WebSocketConnection>(
            new AppleWebSocketConnection(
                session, task, request.maximum_message_bytes,
                request.ping_interval, request.pong_timeout,
                request.ping_immediately, request.close_mode));
    }
}
