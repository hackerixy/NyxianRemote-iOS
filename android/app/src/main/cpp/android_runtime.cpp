#include "android_runtime.hpp"

#include <jni.h>

#include <libchiaking/platform/crypto/openssl/provider.hpp>
#include <libchiaking/platform/default_factory.hpp>
#include <libchiaking/platform/http/curl/provider.hpp>
#include <libchiaking/platform/net/default.hpp>
#include <libchiaking/platform/runtime/clock_provider.hpp>
#include <libchiaking/platform/runtime/random_provider.hpp>
#include <libchiaking/platform/runtime/threading.hpp>
#include <libchiaking/platform/websocket/curl/provider.hpp>
#include <libchiaking/testing/in_memory_console_store.hpp>
#include <libchiaking/testing/in_memory_credential_store.hpp>
#include <libchiaking/testing/in_memory_record_store.hpp>

#include <map>
#include <mutex>
#include <span>
#include <utility>
#include <vector>

namespace nyxian::android {
namespace {

class MemoryDatacenterStore final : public libchiaking::play::DatacenterStore {
 public:
  auto load(libchiaking::catalog::ServiceGeneration service)
      -> libchiaking::Expected<
          std::vector<libchiaking::play::DatacenterMeasurement>, Error>
      override {
    std::lock_guard lock(mutex_);
    const auto found = values_.find(service);
    if (found == values_.end()) return std::vector<libchiaking::play::DatacenterMeasurement>{};
    return found->second;
  }

  auto save(libchiaking::catalog::ServiceGeneration service,
            std::span<const libchiaking::play::DatacenterMeasurement> values)
      -> libchiaking::Expected<void, Error> override {
    std::lock_guard lock(mutex_);
    values_.insert_or_assign(service, std::vector<libchiaking::play::DatacenterMeasurement>(
        values.begin(), values.end()));
    return {};
  }

 private:
  std::mutex mutex_;
  std::map<libchiaking::catalog::ServiceGeneration,
           std::vector<libchiaking::play::DatacenterMeasurement>> values_;
};

}  // namespace

class AndroidRuntime::State {
 public:
  libchiaking::platform::DefaultThreadingProvider threading;
  libchiaking::platform::SteadyClock clock;
  libchiaking::platform::SystemClock wall_clock;
  libchiaking::platform::SystemSecureRandom random;
  libchiaking::platform::DefaultNetworkProvider network{threading, clock};
  libchiaking::platform::openssl::OpenSslCryptoProvider crypto;
  libchiaking::platform::CurlHttpProvider http{threading};
  libchiaking::platform::CurlWebSocketProvider websocket{threading, clock};
  libchiaking::platform::DefaultPlatformFactory platform{
      libchiaking::platform::PlatformProviders{
          .threading = &threading,
          .clock = &clock,
          .wall_clock = &wall_clock,
          .random = &random,
          .network = &network,
          .crypto = &crypto,
          .http = &http,
          .websocket = &websocket,
      }};
  libchiaking::testing::InMemoryCredentialStore credentials{threading};
  libchiaking::testing::InMemoryConsoleStore consoles{threading};
  libchiaking::testing::InMemoryRecordStore records{threading};
  MemoryDatacenterStore datacenters;
};

AndroidRuntime::AndroidRuntime() : state_(std::make_unique<State>()) {
  auto opened = libchiaking::ChiakiNg::open(
      state_->platform,
      libchiaking::ChiakiNg::Stores{
          state_->credentials, state_->consoles, state_->datacenters, nullptr,
          state_->records});
  if (!opened) {
    status_ = opened.error() == libchiaking::ChiakiNg::Missing::http
                  ? "Chiaki-ng startup failed: HTTP provider unavailable."
                  : "Chiaki-ng startup failed: cryptography provider unavailable.";
    return;
  }
  engine_.emplace(std::move(*opened));

  const auto users = engine_->users().welcome_back();
  const auto consoles = engine_->consoles().remember_saved();
  status_ = "Chiaki-ng runtime ready. OpenSSL, HTTPS and WebSocket providers are active.";
  if (!users) status_ += " User storage is unavailable.";
  if (!consoles) status_ += " Console storage is unavailable.";
}

AndroidRuntime::~AndroidRuntime() = default;

auto initialize_runtime() -> AndroidRuntime& {
  static AndroidRuntime runtime;
  return runtime;
}

}  // namespace nyxian::android

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeInitialize(
    JNIEnv* env, jclass) {
  const auto& status = nyxian::android::initialize_runtime().status();
  return env->NewStringUTF(status.c_str());
}
