#import "ChiakiHTTPProvider.h"

#import <Foundation/Foundation.h>

#include "../include/libchiaking/detail/secret_string.hpp"

#include <chrono>
#include <cstddef>
#include <string>
#include <vector>

using namespace libchiaking;
using namespace libchiaking::platform;

@interface ChiakiHTTPRedirectDelegate : NSObject <NSURLSessionTaskDelegate>
@end

@implementation ChiakiHTTPRedirectDelegate

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    NSURL *url = response.URL;
    NSString *host = url.host.lowercaseString;
    NSString *path = url.path;
    BOOL isPSNAuthorizeRedirect =
        [host isEqualToString:@"ca.account.sony.com"] &&
        ([path isEqualToString:@"/api/authz/v3/oauth/authorize"] ||
         [path isEqualToString:@"/api/v1/oauth/authorize"]);

    // Chiaki-ng must inspect the original 302 Location header to extract the
    // one-time OAuth authorization code. Following it turns the redirect into
    // a final 200 HTML page and incorrectly looks like an interactive-login
    // challenge.
    completionHandler(isPSNAuthorizeRedirect ? nil : request);
}

@end

namespace {



struct HTTPResult {
    NSData *data = nil;
    NSHTTPURLResponse *response = nil;
    NSError *error = nil;
};

HttpError mapError(NSError *error) {
    if (!error) return HttpError::backend_failure;

    if (error.code == NSURLErrorCancelled)
        return HttpError::cancelled;

    if (error.code == NSURLErrorTimedOut)
        return HttpError::timed_out;

    if (error.code == NSURLErrorServerCertificateUntrusted ||
        error.code == NSURLErrorServerCertificateHasBadDate ||
        error.code == NSURLErrorServerCertificateHasUnknownRoot ||
        error.code == NSURLErrorServerCertificateNotYetValid)
        return HttpError::tls_trust_failed;

    if (error.code == NSURLErrorCannotFindHost ||
        error.code == NSURLErrorCannotConnectToHost ||
        error.code == NSURLErrorDNSLookupFailed ||
        error.code == NSURLErrorNetworkConnectionLost ||
        error.code == NSURLErrorNotConnectedToInternet)
        return HttpError::disconnected;

    return HttpError::backend_failure;
}

NSString *stringFromUTF8(std::string_view value) {
    return [[NSString alloc] initWithBytes:value.data()
                                    length:value.size()
                                  encoding:NSUTF8StringEncoding];
}

}

auto nyxian::ChiakiHTTPProvider::perform(
    const HttpRequest& request,
    const StopToken& stop_token
) -> Expected<HttpResponse, HttpError> {

    @autoreleasepool {
        if (stop_token.stop_requested())
            return unexpected(HttpError::cancelled);

        const auto urlText = request.url.view();

        if (urlText.empty())
            return unexpected(HttpError::invalid_url);

        NSString *urlString = stringFromUTF8(urlText);
        NSURL *url = [NSURL URLWithString:urlString];

        if (!url ||
            !url.scheme ||
            !([url.scheme.lowercaseString isEqualToString:@"https"] ||
              [url.scheme.lowercaseString isEqualToString:@"http"])) {
            return unexpected(HttpError::invalid_url);
        }

        const auto &tls = request.tls_configuration;

        // Never silently ignore custom certificate requirements.
        if (tls.trust_mode != TlsTrustMode::system)
            return unexpected(HttpError::unsupported);

        // Proxy handling must be explicit rather than silently ignored.
        if (tls.proxy_policy == HttpProxyPolicy::explicit_proxy)
            return unexpected(HttpError::unsupported);

        NSURLSessionConfiguration *configuration =
            [NSURLSessionConfiguration ephemeralSessionConfiguration];

        configuration.URLCache = nil;
        configuration.requestCachePolicy =
            NSURLRequestReloadIgnoringLocalCacheData;

        if (request.total_timeout.count() < 0 ||
            request.connect_timeout.count() < 0) {
            return unexpected(HttpError::backend_failure);
        }

        configuration.timeoutIntervalForRequest =
            request.total_timeout.count() > 0
                ? request.total_timeout.count() / 1000.0
                : 60.0;

        configuration.timeoutIntervalForResource =
            request.total_timeout.count() > 0
                ? request.total_timeout.count() / 1000.0
                : 60.0;

        NSMutableURLRequest *nativeRequest =
            [NSMutableURLRequest requestWithURL:url];

        nativeRequest.HTTPMethod =
            [NSString stringWithUTF8String:http_method_name(request.method)];

        for (const auto &header : request.headers) {
            NSString *name = stringFromUTF8(header.name);
            NSString *value = stringFromUTF8(header.value.view());

            if (!name || !value ||
                [value containsString:@"\r"] ||
                [value containsString:@"\n"]) {
                return unexpected(HttpError::backend_failure);
            }

            [nativeRequest addValue:value forHTTPHeaderField:name];
        }

        const auto body = request.body.bytes();

        if (request.method == HttpMethod::post ||
            request.method == HttpMethod::delete_ ||
            request.method == HttpMethod::put ||
            request.method == HttpMethod::patch) {

            nativeRequest.HTTPBody =
                [NSData dataWithBytes:body.data()
                               length:body.size()];
        }

        dispatch_semaphore_t semaphore =
            dispatch_semaphore_create(0);

        __block HTTPResult result;

        // Keep OAuth authorize redirects intact so the PSN auth layer can
        // validate the redirect URI and extract its one-time authorization code.
        ChiakiHTTPRedirectDelegate *redirectDelegate =
            [[ChiakiHTTPRedirectDelegate alloc] init];
        NSURLSession *session =
            [NSURLSession sessionWithConfiguration:configuration
                                          delegate:redirectDelegate
                                     delegateQueue:nil];

        NSURLSessionDataTask *task =
            [session dataTaskWithRequest:nativeRequest
                       completionHandler:^(NSData *data,
                                           NSURLResponse *response,
                                           NSError *error) {
                result.data = data;
                result.response = (NSHTTPURLResponse *)response;
                result.error = error;
                dispatch_semaphore_signal(semaphore);
            }];

        [task resume];

        while (true) {
            if (stop_token.stop_requested()) {
                [task cancel];
                [session invalidateAndCancel];
                return unexpected(HttpError::cancelled);
            }

            long waitResult = dispatch_semaphore_wait(
                semaphore,
                dispatch_time(DISPATCH_TIME_NOW,
                              50 * NSEC_PER_MSEC));

            if (waitResult == 0)
                break;
        }

        [session finishTasksAndInvalidate];

        if (result.error)
            return unexpected(mapError(result.error));

        if (!result.response)
            return unexpected(HttpError::disconnected);

        NSData *data = result.data ?: [NSData data];

        if (request.maximum_response_bytes > 0 &&
            data.length > request.maximum_response_bytes) {
            return unexpected(HttpError::response_too_large);
        }

        if (stop_token.stop_requested())
            return unexpected(HttpError::cancelled);

        HttpResponse output;

        output.status_code =
            static_cast<std::uint16_t>(result.response.statusCode);

        output.final_url =
            SecretString(result.response.URL.absoluteString.UTF8String ?: "");

        if (request.method != HttpMethod::head && data.length > 0) {
            auto *bytes =
                static_cast<const std::byte *>(data.bytes);

            auto converted = SecretBytes::from_bytes(
                std::span<const std::byte>(bytes, data.length));

            if (!converted)
                return unexpected(HttpError::backend_failure);

            output.body = std::move(*converted);
        }

        NSDictionary *headers = result.response.allHeaderFields;

        for (id key in headers) {
            NSString *name = [key description];
            NSString *value = [headers[key] description];

            if (!name || !value) continue;

            output.headers.push_back({
                std::string(name.UTF8String ?: ""),
                SecretString(value.UTF8String ?: "")
            });
        }

        return output;
    }
}
