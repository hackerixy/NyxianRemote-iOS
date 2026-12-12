#include "src/platform/curl/transfer.hpp"

#include "src/core/utils/memory/c_handle.hpp"
#include "src/core/utils/text/ascii.hpp"
#include "src/platform/curl/header_list.hpp"

#include <algorithm>
#include <array>
#include <cstdio>
#include <limits>
#if defined(__ANDROID__)
#include <dirent.h>
#endif

namespace libchiaking::platform::curl_detail {

bool ready() noexcept {
  static const CURLcode initialized = curl_global_init(CURL_GLOBAL_DEFAULT);
  return initialized == CURLE_OK;
}

bool contains_nul(std::string_view value) noexcept {
  return value.find('\0') != std::string_view::npos;
}

bool acceptable_header(std::string_view name, std::string_view value) noexcept {
  const auto token = [](char character) {
    return text::ascii_alnum(character) ||
           http_token_punctuation.find(character) != std::string_view::npos;
  };
  return !name.empty() && std::ranges::all_of(name, token) &&
         !contains_nul(value) &&
         value.find_first_of("\r\n") == std::string_view::npos;
}

auto url_scheme(std::string_view url) -> std::optional<std::string> {
  if (url.empty() || contains_nul(url)) return std::nullopt;
  const auto text = terminated(url);
  const memory::CHandle<CURLU, curl_url_cleanup> parsed(curl_url());
  if (!parsed ||
      curl_url_set(parsed.get(), CURLUPART_URL, text.data(), 0) != CURLUE_OK)
    return std::nullopt;
  char* raw_scheme = nullptr;
  if (curl_url_get(parsed.get(), CURLUPART_SCHEME, &raw_scheme, 0) != CURLUE_OK)
    return std::nullopt;
  const memory::CHandle<char, curl_free> scheme(raw_scheme);
  return std::string{scheme.get()};
}

auto milliseconds_option(std::chrono::milliseconds value) noexcept
    -> std::optional<long> {
  if (value.count() < 0 ||
      value.count() > static_cast<std::chrono::milliseconds::rep>(
                          std::numeric_limits<long>::max()))
    return std::nullopt;
  return static_cast<long>(value.count());
}

int stop_on_request(void* stop_token, curl_off_t, curl_off_t, curl_off_t,
                    curl_off_t) noexcept {
  return static_cast<const StopToken*>(stop_token)->stop_requested() ? 1 : 0;
}

bool trust_custom_authorities(CURL* curl,
                              const TlsConfiguration& tls) noexcept {
  if (tls.trust_mode == TlsTrustMode::system) {
#if defined(__ANDROID__)
    // Android's Conscrypt trust store is a directory of PEM certificates,
    // not a CA bundle file. Build an in-memory bundle so OpenSSL-backed
    // libcurl does not also depend on its build-time CAINFO path being present
    // on the device. CURLOPT_CAINFO_BLOB copies the data into the handle.
    try {
      static const std::string system_ca_bundle = [] {
        constexpr std::array<const char*, 2> paths{
            "/apex/com.android.conscrypt/cacerts",
            "/system/etc/security/cacerts"};
        constexpr std::size_t maximum_bundle_bytes = 16 * 1024 * 1024;
        constexpr std::size_t maximum_certificate_bytes = 256 * 1024;
        std::string bundle;
        std::array<char, 4096> buffer{};

        for (const char* path : paths) {
          DIR* directory = opendir(path);
          if (directory == nullptr) continue;
          while (dirent* entry = readdir(directory)) {
            if (entry->d_name[0] == '.') continue;
            const std::string filename = std::string(path) + "/" + entry->d_name;
            std::FILE* file = std::fopen(filename.c_str(), "rb");
            if (file == nullptr) continue;

            std::string certificate;
            bool oversized = false;
            for (;;) {
              const std::size_t count =
                  std::fread(buffer.data(), 1, buffer.size(), file);
              if (count != 0) {
                if (count > maximum_certificate_bytes -
                                std::min(certificate.size(),
                                         maximum_certificate_bytes)) {
                  oversized = true;
                  break;
                }
                certificate.append(buffer.data(), count);
              }
              if (count < buffer.size()) {
                if (std::ferror(file) != 0) oversized = true;
                break;
              }
            }
            std::fclose(file);

            if (oversized ||
                certificate.find("-----BEGIN CERTIFICATE-----") ==
                    std::string::npos)
              continue;
            if (certificate.size() > maximum_bundle_bytes -
                                         std::min(bundle.size(),
                                                  maximum_bundle_bytes)) {
              closedir(directory);
              return std::string{};
            }
            bundle.append(certificate);
            bundle.push_back('\n');
          }
          closedir(directory);
          if (!bundle.empty()) break;
        }
        return bundle;
      }();

      if (system_ca_bundle.empty()) return false;
      curl_blob authorities{
          .data = const_cast<char*>(system_ca_bundle.data()),
          .len = system_ca_bundle.size(),
          .flags = CURL_BLOB_COPY,
      };
      return curl_easy_setopt(curl, CURLOPT_CAINFO_BLOB, &authorities) ==
             CURLE_OK;
    } catch (...) {
      return false;
    }
#else
    return true;
#endif
  }

  curl_blob authorities{
      .data = const_cast<std::byte*>(tls.custom_ca_pem.data()),
      .len = tls.custom_ca_pem.size(),
      .flags = CURL_BLOB_COPY,
  };
  return curl_easy_setopt(curl, CURLOPT_CAINFO_BLOB, &authorities) == CURLE_OK;
}

bool route_through_proxy(CURL* curl, const TlsConfiguration& tls) noexcept {
  switch (tls.proxy_policy) {
    case HttpProxyPolicy::system:
      return true;
    case HttpProxyPolicy::disabled:
      return curl_easy_setopt(curl, CURLOPT_PROXY, "") == CURLE_OK;
    case HttpProxyPolicy::explicit_proxy:
      return curl_easy_setopt(curl, CURLOPT_PROXY,
                              tls.explicit_proxy_url.c_str()) == CURLE_OK;
  }
  return true;
}

}  // namespace libchiaking::platform::curl_detail
