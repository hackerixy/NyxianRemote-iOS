#include "android_runtime.hpp"
#include "android_media_sink.hpp"
#include "android_keystore_bridge.hpp"
#include <android/native_window_jni.h>

#include <jni.h>
#include <libchiaking/detail/users/qr_sign_in.hpp>
#include <libchiaking/detail/kakusan/device_store.hpp>
#include <libchiaking/detail/kakusan/kakusan.hpp>
#include <libchiaking/detail/kakusan/shared_session.hpp>
#include <libchiaking/detail/consoles/host.hpp>
#include <libchiaking/detail/consoles/device_uid.hpp>
#include <libchiaking/detail/consoles/pairing.hpp>
#include <libchiaking/detail/consoles/known_consoles.hpp>
#include <libchiaking/detail/play/preferences.hpp>
#include <libchiaking/platform/runtime/stop_token.hpp>

#include <libchiaking/platform/crypto/openssl/provider.hpp>
#include <libchiaking/platform/default_factory.hpp>
#include <libchiaking/platform/http/curl/provider.hpp>
#include <libchiaking/platform/net/default.hpp>
#include <libchiaking/platform/runtime/clock_provider.hpp>
#include <libchiaking/platform/runtime/random_provider.hpp>
#include <libchiaking/platform/runtime/threading.hpp>
#include <libchiaking/platform/websocket/curl/provider.hpp>
#include <libchiaking/testing/in_memory_record_store.hpp>

#include <algorithm>
#include <chrono>
#include <atomic>
#include <condition_variable>
#include <cstddef>
#include <cstring>
#include <exception>
#include <map>
#include <mutex>
#include <span>
#include <type_traits>
#include <thread>
#include <utility>
#include <vector>

namespace nyxian::android {

namespace {

class QrDeadlineStop final {
 public:
  QrDeadlineStop(std::shared_ptr<libchiaking::platform::StopSource> source,
                 std::chrono::milliseconds timeout)
      : source_(std::move(source)),
        timer_([this, timeout] {
          const auto deadline = std::chrono::steady_clock::now() + timeout;
          while (!finished_.load(std::memory_order_acquire) &&
                 std::chrono::steady_clock::now() < deadline)
            std::this_thread::sleep_for(std::chrono::milliseconds{50});
          if (!finished_.load(std::memory_order_acquire)) {
            timed_out_.store(true, std::memory_order_release);
            source_->request_stop();
          }
        }) {}

  ~QrDeadlineStop() { finish(); }
  QrDeadlineStop(const QrDeadlineStop&) = delete;
  auto operator=(const QrDeadlineStop&) -> QrDeadlineStop& = delete;

  auto token() const noexcept -> libchiaking::platform::StopToken {
    return source_->token();
  }
  auto timed_out() const noexcept -> bool {
    return timed_out_.load(std::memory_order_acquire);
  }
  auto finish() noexcept -> void {
    finished_.store(true, std::memory_order_release);
    if (timer_.joinable()) timer_.join();
  }

 private:
  std::shared_ptr<libchiaking::platform::StopSource> source_;
  std::atomic<bool> finished_{false};
  std::atomic<bool> timed_out_{false};
  std::thread timer_;
};

class AndroidInternetPairingWatcher final
    : public libchiaking::consoles::PairingWatcher {
 public:
  using Observer = std::function<void(int, std::string, std::string)>;

  explicit AndroidInternetPairingWatcher(Observer observer)
      : observer_(std::move(observer)) {}

  void on_stage(libchiaking::consoles::InternetPairingStage stage) override {
    int step = 8;
    std::string message;
    using Stage = libchiaking::consoles::InternetPairingStage;
    switch (stage) {
      case Stage::starting:
        step = 8; message = "Starting secure PS5 pairing…"; break;
      case Stage::opening_session:
        step = 9; message = "Opening a secure PlayStation Network session…"; break;
      case Stage::waking_console:
        step = 10; message = "Waking your PS5 through PlayStation Network…"; break;
      case Stage::connecting:
        step = 11; message = "Connecting to your PS5…"; break;
      case Stage::pairing:
        step = 12; message = "Registering this Android device with your PS5…"; break;
    }
    if (observer_) observer_(step, {}, std::move(message));
  }

  void on_progress(const libchiaking::consoles::PairingProgress& progress) override {
    int step = 8;
    std::string message;
    using Step = libchiaking::consoles::PairingStep;
    switch (progress.step) {
      case Step::starting:
        step = 8; message = "Starting PS5 pairing…"; break;
      case Step::opening_account_session:
        step = 9; message = "Opening your PlayStation Network session…"; break;
      case Step::waking_console:
        step = 10; message = "Waking your PS5…"; break;
      case Step::reaching_console:
        step = 11; message = "Connecting to your PS5…"; break;
      case Step::sending_request:
        step = 12; message = "Registering this Android device with your PS5…"; break;
      case Step::waiting_for_answer:
        step = 12; message = "Waiting for your PS5 to accept registration…"; break;
      case Step::saving:
        step = 13; message = "PS5 accepted. Saving secure pairing keys…"; break;
    }
    if (progress.route) {
      using Route = libchiaking::progress::InternetRoute;
      const auto& route = *progress.route;
      const char* purpose = route.purpose == Route::Purpose::control
          ? "control connection" : "video stream";
      switch (route.step) {
        case Route::Step::opening_account_session:
          message += " Opening PSN route session…"; break;
        case Route::Step::waiting_for_console:
          message += " Waiting for the PS5 to join the internet session…"; break;
        case Route::Step::gathering_candidates:
          message += " Gathering Android network/NAT candidates…"; break;
        case Route::Step::exchanging_offers:
          message += " Exchanging network candidates with the PS5…"; break;
        case Route::Step::testing_candidates:
          message += " Testing direct internet routes to the PS5…"; break;
        case Route::Step::route_chosen:
          message += " Direct internet route found."; break;
        case Route::Step::confirming_route:
          message += " Confirming the selected internet route…"; break;
        case Route::Step::switching_control:
          message += " Switching the " + std::string(purpose) + " to the selected route…"; break;
      }
      if (route.candidates) {
        message += " Candidates: local " + std::to_string(route.candidates->local)
            + ", public " + std::to_string(route.candidates->public_address)
            + ", guessed-port " + std::to_string(route.candidates->port_guessed) + ".";
      }
      if (route.chosen) {
        const char* kind = "discovered";
        switch (*route.chosen) {
          case Route::Kind::local: kind = "local network"; break;
          case Route::Kind::public_address: kind = "public address"; break;
          case Route::Kind::port_guessed: kind = "public address with probed port"; break;
          case Route::Kind::discovered: kind = "discovered address"; break;
        }
        message += " Route: " + std::string(kind) + ".";
      }
    }
    const auto seconds = std::chrono::duration_cast<std::chrono::seconds>(
        progress.elapsed).count();
    message += " (" + std::to_string(seconds) + "s)";
    if (progress.attempt > 1)
      message += " • attempt " + std::to_string(progress.attempt);
    if (observer_) observer_(step, {}, std::move(message));
  }

 private:
  Observer observer_;
};

std::string psnUnansweredText(const libchiaking::users::Unanswered& failure) {
  using Reason = libchiaking::users::Unanswered::Reason;
  switch (failure.reason) {
    case Reason::signed_out: return "PlayStation account is signed out";
    case Reason::sign_in_expired: return "PlayStation sign-in expired; sign in again";
    case Reason::store_access_lapsed: return "PlayStation account access token expired";
    case Reason::remote_play_access_missing: return "PlayStation Remote Play access token is missing";
    case Reason::cancelled: return "PlayStation request was cancelled";
    case Reason::rate_limited: return "PlayStation rate-limited this account; wait and retry";
    case Reason::unavailable: return "PlayStation service or network is unavailable";
    case Reason::rejected: return "PlayStation rejected the request";
    case Reason::malformed: return "PlayStation returned an unreadable response";
    case Reason::old_service_refused: return "PlayStation account service refused the session";
  }
  return "Unknown PlayStation account/network error";
}

std::string pairingFailureText(
    const libchiaking::consoles::PairingFailure& failure) {
  using Reason = libchiaking::consoles::PairingFailure::Reason;
  std::string message;
  switch (failure.reason) {
    case Reason::address_not_for_generation: message = "The address is not valid for this console generation"; break;
    case Reason::unreachable: message = "The PS5 could not be reached through PlayStation Network"; break;
    case Reason::refused: message = "The PS5 refused the registration"; break;
    case Reason::unreadable_reply: message = "The PS5 reply could not be decrypted"; break;
    case Reason::malformed: message = "The PS5 returned an invalid registration response"; break;
    case Reason::timed_out: message = "The PS5 registration timed out"; break;
    case Reason::cancelled: message = "Registration was cancelled"; break;
    case Reason::busy: message = "Another pairing or Remote Play session is active"; break;
    case Reason::not_saved: message = "The PS5 accepted registration, but secure keys could not be saved"; break;
    case Reason::remote_play_disabled: message = "Remote Play is disabled on the PS5"; break;
    case Reason::internet_pairing_missing: message = "Internet pairing is unavailable in this build"; break;
    case Reason::unanswered: message = "PlayStation Network did not authorize the pairing request"; break;
    case Reason::not_available: message = "The required pairing service is unavailable"; break;
    case Reason::needs_online_id: message = "The PlayStation account is missing an online ID"; break;
    case Reason::session_playing: message = "Stop the current Remote Play session before pairing"; break;
  }
  if (failure.internet_stage) {
    using Stage = libchiaking::consoles::InternetPairingStage;
    const char* stage = "unknown";
    switch (*failure.internet_stage) {
      case Stage::starting: stage = "starting"; break;
      case Stage::opening_session: stage = "opening PSN session"; break;
      case Stage::waking_console: stage = "waking PS5"; break;
      case Stage::connecting: stage = "connecting to PS5"; break;
      case Stage::pairing: stage = "registering device"; break;
    }
    message += " (stage: " + std::string(stage) + ")";
  }
  if (!failure.diagnostic.empty())
    message += " [PSN detail: " + std::string(failure.diagnostic) + "]";
  if (failure.http_status)
    message += " [HTTP " + std::to_string(*failure.http_status) + "]";
  if (failure.ps_reason)
    message += " [PlayStation reason " + std::to_string(*failure.ps_reason) + "]";
  if (failure.unanswered) {
    using U = libchiaking::users::Unanswered::Reason;
    const char* detail = "network or account error";
    switch (failure.unanswered->reason) {
      case U::signed_out: detail = "signed out"; break;
      case U::sign_in_expired: detail = "PSN sign-in expired"; break;
      case U::store_access_lapsed: detail = "PSN access token expired"; break;
      case U::remote_play_access_missing: detail = "Remote Play access missing"; break;
      case U::cancelled: detail = "request cancelled"; break;
      case U::rate_limited: detail = "PSN rate limited the request"; break;
      case U::unavailable: detail = "PSN service unavailable"; break;
      case U::rejected: detail = "PSN rejected the request"; break;
      case U::malformed: detail = "PSN response was malformed"; break;
      case U::old_service_refused: detail = "PlayStation service refused the request"; break;
    }
    message += " [PSN: " + std::string(detail);
    if (failure.unanswered->http_status)
      message += ", HTTP " + std::to_string(failure.unanswered->http_status);
    message += "]";
  }
  return message;
}

}  // namespace


class AndroidRuntime::AndroidSessionEvents final : public libchiaking::play::SessionEvents {
 public:
  void on_state(libchiaking::play::SessionState state) override {
    std::lock_guard lock(mutex_);
    switch (state) {
      case libchiaking::play::SessionState::connecting: status_ = "Connecting to PS5…"; break;
      case libchiaking::play::SessionState::playing: status_ = "Remote Play connected."; break;
      case libchiaking::play::SessionState::leaving: status_ = "Disconnecting from PS5…"; break;
      case libchiaking::play::SessionState::ended: status_ = "Remote Play session ended."; break;
    }
  }
  void on_ended(const libchiaking::play::Outcome&) override {
    std::lock_guard lock(mutex_);
    status_ = "Remote Play session ended. Check the PS5 and network, then reconnect.";
  }
  auto status() const -> std::string {
    std::lock_guard lock(mutex_);
    return status_;
  }
 private:
  mutable std::mutex mutex_;
  std::string status_{"Remote Play ready."};
};

class AndroidRuntime::AndroidWatchPartyObserver final
    : public libchiaking::kakusan::SharedSessionObserver {
 public:
  void on_event(libchiaking::kakusan::SharedSessionEvent event) override {
    std::lock_guard lock(mutex_);
    std::visit([this](auto&& item) {
      using T = std::decay_t<decltype(item)>;
      if constexpr (std::is_same_v<T, libchiaking::kakusan::SharedSession::InvitationReady>) {
        invite_text_ = std::string(item.invitation.text());
        status_ = "Watch Party invitation ready. Share the invite text with your guest.";
      } else if constexpr (std::is_same_v<T, libchiaking::kakusan::SharedSession::PlayerIdentified>) {
        latest_guest_ = item.guest;
        status_ = "Guest identified. Confirm the four-digit code with them.";
      } else if constexpr (std::is_same_v<T, libchiaking::kakusan::SharedSession::CodeToReadOut>) {
        latest_guest_ = item.guest;
        verification_code_ = std::string(item.code.digits());
        status_ = "Read this verification code to your guest: " + verification_code_;
      } else if constexpr (std::is_same_v<T, libchiaking::kakusan::SharedSession::StreamShared>) {
        stream_ready_ = true;
        ended_ = false;
        invite_text_.clear();
        verification_code_.clear();
        status_ = "Watch Party is live. You can invite a guest.";
      } else if constexpr (std::is_same_v<T, libchiaking::kakusan::SharedSession::PlayerChanged>) {
        if (item.player.progress == libchiaking::kakusan::Progress::waiting_for_seat)
          status_ = "Guest verified. Assign Player 2 using their PSN Account ID.";
        else if (item.player.progress == libchiaking::kakusan::Progress::getting_ready)
          status_ = "PS5 is preparing the guest controller…";
        else if (item.player.progress == libchiaking::kakusan::Progress::playing)
          status_ = "Guest is connected and receiving the shared stream.";
        else if (item.player.progress == libchiaking::kakusan::Progress::gone)
          status_ = "Guest left or the connection ended.";
      } else if constexpr (std::is_same_v<T, libchiaking::kakusan::SharedSession::PlayerSeated>) {
        status_ = "Guest controller connected.";
      } else if constexpr (std::is_same_v<T, libchiaking::kakusan::SharedSession::SharingFailed>) {
        status_ = "Watch Party unavailable: " + std::string(item.refusal.name());
      } else if constexpr (std::is_same_v<T, libchiaking::kakusan::SharedSession::SharingEnded>) {
        stream_ready_ = false;
        ended_ = true;
        status_ = "Watch Party ended. Start a new session to reconnect.";
      }
    }, std::move(event));
  }
  auto stream_ready() const -> bool {
    std::lock_guard lock(mutex_);
    return stream_ready_;
  }
  auto text() const -> std::string {
    std::lock_guard lock(mutex_);
    if (!verification_code_.empty()) return "Verification code: " + verification_code_;
    if (!invite_text_.empty()) return invite_text_;
    return status_;
  }
  auto status() const -> std::string {
    std::lock_guard lock(mutex_);
    return status_;
  }
  auto ended() const -> bool {
    std::lock_guard lock(mutex_);
    return ended_;
  }
  auto latest_guest() const -> std::optional<libchiaking::kakusan::GuestId> {
    std::lock_guard lock(mutex_);
    return latest_guest_;
  }
 private:
  mutable std::mutex mutex_;
  std::optional<libchiaking::kakusan::GuestId> latest_guest_;
  bool stream_ready_{};
  bool ended_{};
  std::string invite_text_;
  std::string verification_code_;
  std::string status_{"Watch Party is starting…"};
};

namespace {

namespace chiaki_users = libchiaking::users;
namespace chiaki_consoles = libchiaking::consoles;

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


class AndroidDeviceStore final : public libchiaking::kakusan::DeviceStore {
  using Identity = libchiaking::kakusan::IdentityKey;
  using Fingerprint = libchiaking::kakusan::Fingerprint;
  using SavedIdentity = libchiaking::kakusan::SavedIdentity;
  using SavedDevice = libchiaking::kakusan::SavedDevice;
  using Error = libchiaking::kakusan::DeviceStore::Error;

  static void wipe(std::vector<std::byte>& bytes) {
    volatile std::byte* p = bytes.data();
    for (std::size_t i = 0; i < bytes.size(); ++i) p[i] = std::byte{0};
    bytes.clear();
  }
  struct Writer {
    std::vector<std::byte> bytes;
    void u8(std::uint8_t v) { bytes.push_back(static_cast<std::byte>(v)); }
    void u32(std::uint32_t v) {
      for (unsigned i = 0; i < 4; ++i) u8(static_cast<std::uint8_t>(v >> (8U * i)));
    }
    void u64(std::uint64_t v) {
      for (unsigned i = 0; i < 8; ++i) u8(static_cast<std::uint8_t>(v >> (8U * i)));
    }
    void raw(std::span<const std::byte> value) { bytes.insert(bytes.end(), value.begin(), value.end()); }
    bool string(std::string_view value, std::size_t limit) {
      if (value.size() > limit) return false;
      u32(static_cast<std::uint32_t>(value.size()));
      raw(std::as_bytes(std::span{value.data(), value.size()}));
      return true;
    }
  };
  struct Reader {
    std::span<const std::byte> bytes;
    std::size_t pos{};
    bool u8(std::uint8_t& v) {
      if (pos >= bytes.size()) return false;
      v = std::to_integer<std::uint8_t>(bytes[pos++]); return true;
    }
    bool u32(std::uint32_t& v) {
      v = 0; for (unsigned i=0; i<4; ++i) { std::uint8_t x; if(!u8(x)) return false; v |= std::uint32_t{x} << (8U*i); } return true;
    }
    bool u64(std::uint64_t& v) {
      v = 0; for (unsigned i=0; i<8; ++i) { std::uint8_t x; if(!u8(x)) return false; v |= std::uint64_t{x} << (8U*i); } return true;
    }
    bool raw(std::span<std::byte> out) {
      if (pos > bytes.size() || out.size() > bytes.size()-pos) return false;
      std::copy_n(bytes.begin()+static_cast<std::ptrdiff_t>(pos), out.size(), out.begin());
      pos += out.size(); return true;
    }
    bool string(std::string& out, std::size_t limit) {
      std::uint32_t n; if(!u32(n) || n>limit || pos>bytes.size() || n>bytes.size()-pos) return false;
      out.assign(reinterpret_cast<const char*>(bytes.data()+pos), n); pos += n; return true;
    }
  };
  template<class T> static auto expected_error() {
    return libchiaking::unexpected(T::unavailable);
  }
  static auto millis(std::chrono::system_clock::time_point t) -> std::uint64_t {
    return static_cast<std::uint64_t>(std::chrono::duration_cast<std::chrono::milliseconds>(t.time_since_epoch()).count());
  }
 public:
  auto load_identity() -> libchiaking::Expected<std::optional<SavedIdentity>, Error> override {
    std::lock_guard lock(mutex_);
    std::vector<std::byte> bytes; bool found=false;
    if (!keystore::get("kakusan_identity_v1", bytes, found)) return libchiaking::unexpected(Error::unavailable);
    if (!found) return std::optional<SavedIdentity>{};
    if (bytes.size()!=97 || bytes[0]!=std::byte{1}) { wipe(bytes); return libchiaking::unexpected(Error::unavailable); }
    SavedIdentity identity;
    std::memcpy(identity.seed.data(), bytes.data()+1, 32);
    Identity::Bytes key{}; Fingerprint::Bytes fingerprint{};
    std::memcpy(key.data(), bytes.data()+33, 32);
    std::memcpy(fingerprint.data(), bytes.data()+65, 32);
    identity.key = Identity{key}; identity.fingerprint = Fingerprint{fingerprint};
    wipe(bytes);
    return std::optional<SavedIdentity>{std::move(identity)};
  }
  auto save_identity(const SavedIdentity& identity) -> libchiaking::Expected<void, Error> override {
    std::lock_guard lock(mutex_);
    Writer w; w.u8(1);
    w.raw(identity.seed.span()); w.raw(identity.key.bytes()); w.raw(identity.fingerprint.bytes());
    const bool ok=keystore::put("kakusan_identity_v1", w.bytes);
    wipe(w.bytes);
    if (!ok) return libchiaking::unexpected(Error::unavailable);
    return {};
  }
  auto load_devices() -> libchiaking::Expected<std::vector<SavedDevice>, Error> override {
    std::lock_guard lock(mutex_);
    std::vector<std::byte> bytes; bool found=false;
    if (!keystore::get("kakusan_devices_v1", bytes, found)) return libchiaking::unexpected(Error::unavailable);
    if (!found) return std::vector<SavedDevice>{};
    Reader r{bytes}; std::uint8_t version; std::uint32_t count;
    if (!r.u8(version) || version!=1 || !r.u32(count) || count>512) { wipe(bytes); return libchiaking::unexpected(Error::unavailable); }
    std::vector<SavedDevice> devices; devices.reserve(count);
    for (std::uint32_t i=0;i<count;++i) {
      Identity::Bytes key{}; Fingerprint::Bytes fp{}; std::string nickname; std::uint64_t first{},last{};
      if (!r.raw(key) || !r.string(nickname,256) || !r.u64(first) || !r.u64(last) || !r.raw(fp)) {
        wipe(bytes); return libchiaking::unexpected(Error::unavailable);
      }
      devices.push_back(SavedDevice{Identity{key},std::move(nickname),
        std::chrono::system_clock::time_point{std::chrono::milliseconds{static_cast<std::int64_t>(first)}},
        std::chrono::system_clock::time_point{std::chrono::milliseconds{static_cast<std::int64_t>(last)}},
        Fingerprint{fp}});
    }
    const bool valid=r.pos==bytes.size(); wipe(bytes);
    if (!valid) return libchiaking::unexpected(Error::unavailable);
    return devices;
  }
  auto save(const SavedDevice& device) -> libchiaking::Expected<void, Error> override {
    std::lock_guard lock(mutex_);
    auto loaded=load_devices_unlocked();
    if (!loaded) return libchiaking::unexpected(Error::unavailable);
    auto& devices=*loaded;
    auto it=std::ranges::find(devices,device.key,&SavedDevice::key);
    if (it==devices.end()) devices.push_back(device); else *it=device;
    return save_devices_unlocked(devices);
  }
  auto remove(const Identity& key) -> libchiaking::Expected<void, Error> override {
    std::lock_guard lock(mutex_);
    auto loaded=load_devices_unlocked();
    if (!loaded) return libchiaking::unexpected(Error::unavailable);
    std::erase_if(*loaded,[&](const SavedDevice& device){return device.key==key;});
    return save_devices_unlocked(*loaded);
  }
 private:
  auto load_devices_unlocked() -> libchiaking::Expected<std::vector<SavedDevice>, Error> {
    std::vector<std::byte> bytes; bool found=false;
    if (!keystore::get("kakusan_devices_v1",bytes,found)) return libchiaking::unexpected(Error::unavailable);
    if (!found) return std::vector<SavedDevice>{};
    Reader r{bytes}; std::uint8_t version; std::uint32_t count;
    if (!r.u8(version)||version!=1||!r.u32(count)||count>512) { wipe(bytes); return libchiaking::unexpected(Error::unavailable); }
    std::vector<SavedDevice> devices; devices.reserve(count);
    for(std::uint32_t i=0;i<count;++i) {
      Identity::Bytes key{}; Fingerprint::Bytes fp{}; std::string nickname; std::uint64_t first{},last{};
      if(!r.raw(key)||!r.string(nickname,256)||!r.u64(first)||!r.u64(last)||!r.raw(fp)) { wipe(bytes); return libchiaking::unexpected(Error::unavailable); }
      devices.push_back(SavedDevice{Identity{key},std::move(nickname),
        std::chrono::system_clock::time_point{std::chrono::milliseconds{static_cast<std::int64_t>(first)}},
        std::chrono::system_clock::time_point{std::chrono::milliseconds{static_cast<std::int64_t>(last)}},
        Fingerprint{fp}});
    }
    const bool valid=r.pos==bytes.size(); wipe(bytes);
    if(!valid) return libchiaking::unexpected(Error::unavailable);
    return devices;
  }
  auto save_devices_unlocked(const std::vector<SavedDevice>& devices) -> libchiaking::Expected<void, Error> {
    if(devices.size()>512) return libchiaking::unexpected(Error::unavailable);
    Writer w; w.u8(1); w.u32(static_cast<std::uint32_t>(devices.size()));
    for(const auto& d:devices) {
      w.raw(d.key.bytes()); if(!w.string(d.nickname,256)) { wipe(w.bytes); return libchiaking::unexpected(Error::unavailable); }
      w.u64(millis(d.first_verified)); w.u64(millis(d.last_seen)); w.raw(d.fingerprint.bytes());
    }
    const bool ok=keystore::put("kakusan_devices_v1",w.bytes); wipe(w.bytes);
    if(!ok) return libchiaking::unexpected(Error::unavailable);
    return {};
  }
  std::mutex mutex_;
};

}  // namespace

class AndroidConsoleStore final : public libchiaking::consoles::ConsoleStore {
  using HardwareId = chiaki_consoles::HardwareId;
  using DeviceUid = chiaki_consoles::DeviceUid;
  using PairingKeys = chiaki_consoles::PairingKeys;
  using SavedConsole = chiaki_consoles::SavedConsole;
  using SavedPairing = chiaki_consoles::SavedPairing;
  using Saved = chiaki_consoles::ConsoleStore::Saved;
  using Error = chiaki_consoles::ConsoleStore::Error;

  struct Writer {
    std::vector<std::byte> b;
    void u8(std::uint8_t v) { b.push_back(static_cast<std::byte>(v)); }
    void u32(std::uint32_t v) { for(unsigned i=0;i<4;++i) u8(static_cast<std::uint8_t>(v>>(i*8U))); }
    void u64(std::uint64_t v) { for(unsigned i=0;i<8;++i) u8(static_cast<std::uint8_t>(v>>(i*8U))); }
    void raw(std::span<const std::byte> v) { b.insert(b.end(),v.begin(),v.end()); }
    bool str(std::string_view s,std::size_t max) { if(s.size()>max)return false;u32(static_cast<std::uint32_t>(s.size()));raw(std::as_bytes(std::span{s.data(),s.size()}));return true; }
  };
  struct Reader {
    std::span<const std::byte> b; std::size_t p{};
    bool u8(std::uint8_t& v){if(p>=b.size())return false;v=std::to_integer<std::uint8_t>(b[p++]);return true;}
    bool u32(std::uint32_t& v){v=0;for(unsigned i=0;i<4;++i){std::uint8_t x;if(!u8(x))return false;v|=std::uint32_t{x}<<(i*8U);}return true;}
    bool u64(std::uint64_t& v){v=0;for(unsigned i=0;i<8;++i){std::uint8_t x;if(!u8(x))return false;v|=std::uint64_t{x}<<(i*8U);}return true;}
    bool raw(std::span<std::byte> out){if(p>b.size()||out.size()>b.size()-p)return false;std::copy_n(b.begin()+static_cast<std::ptrdiff_t>(p),out.size(),out.begin());p+=out.size();return true;}
    bool str(std::string& s,std::size_t max){std::uint32_t n;if(!u32(n)||n>max||p>b.size()||n>b.size()-p)return false;s.assign(reinterpret_cast<const char*>(b.data()+p),n);p+=n;return true;}
  };
  static void wipe(std::vector<std::byte>& b){volatile std::byte* p=b.data();for(std::size_t i=0;i<b.size();++i)p[i]=std::byte{0};b.clear();}
  auto load_unlocked() -> libchiaking::Expected<Saved,Error> {
    std::vector<std::byte> bytes; bool found=false;
    if(!keystore::get("ps5_console_store_v1",bytes,found))return libchiaking::unexpected(Error::unavailable);
    if(!found)return Saved{};
    Reader r{bytes};std::uint8_t version;std::uint32_t count;
    Saved saved;
    if(!r.u8(version)||version!=1||!r.u32(count)||count>256){wipe(bytes);return libchiaking::unexpected(Error::unavailable);}
    for(std::uint32_t i=0;i<count;++i){
      std::array<std::byte,HardwareId::size> hw{};std::uint8_t family{},source{};std::string name;
      if(!r.raw(hw)||!r.u8(family)||family>3||!r.u8(source)||source>4||!r.str(name,255)){wipe(bytes);return libchiaking::unexpected(Error::unavailable);}
      auto id=HardwareId::from_bytes(hw);if(!id){wipe(bytes);return libchiaking::unexpected(Error::unavailable);}
      chiaki_consoles::Firmware fw{static_cast<chiaki_consoles::Firmware::Family>(family)};
      auto display=source==0?std::optional<chiaki_consoles::ConsoleName>{chiaki_consoles::ConsoleName::of(fw.generation())}:chiaki_consoles::ConsoleName::create(std::move(name),static_cast<chiaki_consoles::ConsoleName::Source>(source));
      if(!display){wipe(bytes);return libchiaking::unexpected(Error::unavailable);}
      std::uint8_t has_host;if(!r.u8(has_host)||has_host>1){wipe(bytes);return libchiaking::unexpected(Error::unavailable);}
      std::optional<chiaki_consoles::Host> host;
      if(has_host){std::string text;if(!r.str(text,255)){wipe(bytes);return libchiaking::unexpected(Error::unavailable);}auto parsed=chiaki_consoles::Host::create(text,fw.generation());if(!parsed){wipe(bytes);return libchiaking::unexpected(Error::unavailable);}host=*parsed;}
      saved.consoles.push_back(SavedConsole{*id,fw,*display,host});
    }
    if(!r.u32(count)||count>512){wipe(bytes);return libchiaking::unexpected(Error::unavailable);}
    for(std::uint32_t i=0;i<count;++i){
      std::uint64_t account_value{};std::array<std::byte,HardwareId::size> hw{};
      std::array<std::byte,PairingKeys::registration_key_size> registration{};
      std::array<std::byte,PairingKeys::remote_play_key_size> remote{};std::uint32_t key_type{};std::uint8_t has_uid{};
      if(!r.u64(account_value)||account_value==0||!r.raw(hw)||!r.raw(registration)||!r.raw(remote)||!r.u32(key_type)||!r.u8(has_uid)||has_uid>1){wipe(bytes);return libchiaking::unexpected(Error::unavailable);}
      auto id=HardwareId::from_bytes(hw);auto keys=PairingKeys::create(registration,remote,key_type);
      if(!id||!keys){wipe(bytes);return libchiaking::unexpected(Error::unavailable);}
      std::optional<DeviceUid> uid;
      if(has_uid){std::array<std::byte,DeviceUid::size> raw_uid{};if(!r.raw(raw_uid)){wipe(bytes);return libchiaking::unexpected(Error::unavailable);}uid=DeviceUid::from_bytes(raw_uid);if(!uid){wipe(bytes);return libchiaking::unexpected(Error::unavailable);}}
      saved.pairings.push_back(SavedPairing{libchiaking::AccountId{account_value},*id,std::move(*keys),uid});
    }
    const bool valid=r.p==bytes.size();wipe(bytes);
    if(!valid)return libchiaking::unexpected(Error::unavailable);
    return saved;
  }
  auto save_unlocked(const Saved& saved) -> libchiaking::Expected<void,Error> {
    if(saved.consoles.size()>256||saved.pairings.size()>512)return libchiaking::unexpected(Error::unavailable);
    Writer w;w.u8(1);w.u32(static_cast<std::uint32_t>(saved.consoles.size()));
    for(const auto& c:saved.consoles){
      w.raw(c.hardware_id.bytes());w.u8(static_cast<std::uint8_t>(c.firmware.family()));w.u8(static_cast<std::uint8_t>(c.name.source()));
      if(!w.str(c.name.text(),255)){wipe(w.b);return libchiaking::unexpected(Error::unavailable);}
      w.u8(c.last_address?1:0);if(c.last_address&&!w.str(c.last_address->text(),255)){wipe(w.b);return libchiaking::unexpected(Error::unavailable);}
    }
    w.u32(static_cast<std::uint32_t>(saved.pairings.size()));
    for(const auto& p:saved.pairings){
      w.u64(p.account.value());w.raw(p.console.bytes());w.raw(p.keys.registration_key());w.raw(p.keys.remote_play_key());w.u32(p.keys.key_type());
      w.u8(p.device_uid?1:0);if(p.device_uid)w.raw(p.device_uid->bytes());
    }
    const bool ok=keystore::put("ps5_console_store_v1",w.b);wipe(w.b);
    if(!ok)return libchiaking::unexpected(Error::unavailable);
    return {};
  }
 public:
  auto load_saved_consoles()->libchiaking::Expected<Saved,Error> override {std::lock_guard lock(mutex_);return load_unlocked();}
  auto save(const SavedConsole& console)->libchiaking::Expected<void,Error> override {
    std::lock_guard lock(mutex_);auto loaded=load_unlocked();if(!loaded)return libchiaking::unexpected(Error::unavailable);
    auto& rows=loaded->consoles;auto it=std::ranges::find(rows,console.hardware_id,&SavedConsole::hardware_id);
    if(it==rows.end())rows.push_back(console);else *it=console;return save_unlocked(*loaded);
  }
  auto save(const SavedPairing& pairing)->libchiaking::Expected<void,Error> override {
    std::lock_guard lock(mutex_);auto loaded=load_unlocked();if(!loaded)return libchiaking::unexpected(Error::unavailable);
    auto& rows=loaded->pairings;auto it=std::ranges::find_if(rows,[&](const SavedPairing& p){return p.account==pairing.account&&p.console==pairing.console;});
    if(it==rows.end())rows.push_back(pairing.clone());else *it=pairing.clone();return save_unlocked(*loaded);
  }
  auto remove_pairing(libchiaking::AccountId account,HardwareId console)->libchiaking::Expected<void,Error> override {
    std::lock_guard lock(mutex_);auto loaded=load_unlocked();if(!loaded)return libchiaking::unexpected(Error::unavailable);
    std::erase_if(loaded->pairings,[&](const SavedPairing& p){return p.account==account&&p.console==console;});return save_unlocked(*loaded);
  }
  auto remove_console(HardwareId console)->libchiaking::Expected<void,Error> override {
    std::lock_guard lock(mutex_);auto loaded=load_unlocked();if(!loaded)return libchiaking::unexpected(Error::unavailable);
    std::erase_if(loaded->consoles,[&](const SavedConsole& c){return c.hardware_id==console;});
    std::erase_if(loaded->pairings,[&](const SavedPairing& p){return p.console==console;});return save_unlocked(*loaded);
  }
 private:
  std::mutex mutex_;
};

class AndroidCredentialStore final : public libchiaking::users::CredentialStore {
  using Error=chiaki_users::CredentialStore::Error;
  using SignIn=chiaki_users::SavedSignIn;
  using Home=chiaki_users::SavedHomeUser;
  using Time=SignIn::Time;
  struct W {
    std::vector<std::byte> b;
    void u8(std::uint8_t v){b.push_back(static_cast<std::byte>(v));}
    void u32(std::uint32_t v){for(unsigned i=0;i<4;++i)u8(static_cast<std::uint8_t>(v>>(8U*i)));}
    void u64(std::uint64_t v){for(unsigned i=0;i<8;++i)u8(static_cast<std::uint8_t>(v>>(8U*i)));}
    void raw(std::span<const std::byte> x){b.insert(b.end(),x.begin(),x.end());}
    bool str(std::string_view s,std::size_t max){if(s.size()>max)return false;u32(static_cast<std::uint32_t>(s.size()));raw(std::as_bytes(std::span{s.data(),s.size()}));return true;}
    void opt_time(const std::optional<Time>& t){u8(t?1:0);if(t)u64(static_cast<std::uint64_t>(std::chrono::duration_cast<std::chrono::milliseconds>(t->time_since_epoch()).count()));}
    void time(Time t){u64(static_cast<std::uint64_t>(std::chrono::duration_cast<std::chrono::milliseconds>(t.time_since_epoch()).count()));}
    void opt_string(const std::optional<std::string>& s,std::size_t max){u8(s?1:0);if(s)str(*s,max);}
    void opt_bool(const std::optional<bool>& v){u8(v?1:0);if(v)u8(*v?1:0);}
  };
  struct R {
    std::span<const std::byte> b;std::size_t p{};
    bool u8(std::uint8_t& v){if(p>=b.size())return false;v=std::to_integer<std::uint8_t>(b[p++]);return true;}
    bool u32(std::uint32_t& v){v=0;for(unsigned i=0;i<4;++i){std::uint8_t x;if(!u8(x))return false;v|=std::uint32_t{x}<<(8U*i);}return true;}
    bool u64(std::uint64_t& v){v=0;for(unsigned i=0;i<8;++i){std::uint8_t x;if(!u8(x))return false;v|=std::uint64_t{x}<<(8U*i);}return true;}
    bool str(std::string& s,std::size_t max){std::uint32_t n;if(!u32(n)||n>max||p>b.size()||n>b.size()-p)return false;s.assign(reinterpret_cast<const char*>(b.data()+p),n);p+=n;return true;}
    bool opt_time(std::optional<Time>& t){std::uint8_t has;if(!u8(has)||has>1)return false;if(!has){t.reset();return true;}std::uint64_t v;if(!u64(v))return false;t=Time{std::chrono::milliseconds{static_cast<std::int64_t>(v)}};return true;}
    bool time(Time& t){std::uint64_t v;if(!u64(v))return false;t=Time{std::chrono::milliseconds{static_cast<std::int64_t>(v)}};return true;}
    bool opt_string(std::optional<std::string>& s,std::size_t max){std::uint8_t has;if(!u8(has)||has>1)return false;if(!has){s.reset();return true;}std::string v;if(!str(v,max))return false;s=std::move(v);return true;}
    bool opt_bool(std::optional<bool>& v){std::uint8_t has;if(!u8(has)||has>1)return false;if(!has){v.reset();return true;}std::uint8_t x;if(!u8(x)||x>1)return false;v=x!=0;return true;}
  };
  static void wipe(std::string& s){volatile char* p=s.data();for(std::size_t i=0;i<s.size();++i)p[i]=0;s.clear();}
  static void wipe(std::vector<std::byte>& b){volatile std::byte* p=b.data();for(std::size_t i=0;i<b.size();++i)p[i]=std::byte{0};b.clear();}
  static bool write_signin(W& w,const SignIn& u){
    w.u64(u.account.value());if(!w.str(u.online_id,256)||!w.str(u.npsso.view(),4096))return false;
    w.u8(u.store?1:0);if(u.store){if(!w.str(u.store->token.view(),8192))return false;w.time(u.store->expires_at);w.opt_time(u.store->obtained_at);}
    w.u8(u.store_refresh?1:0);if(u.store_refresh){if(!w.str(u.store_refresh->token.view(),8192))return false;w.opt_time(u.store_refresh->obtained_at);w.opt_time(u.store_refresh->expires_at);}
    w.u8(u.remote_play?1:0);if(u.remote_play){if(!w.str(u.remote_play->token.view(),8192))return false;w.time(u.remote_play->expires_at);w.opt_time(u.remote_play->obtained_at);}
    w.u8(u.remote_play_refresh?1:0);if(u.remote_play_refresh){if(!w.str(u.remote_play_refresh->token.view(),8192))return false;w.opt_time(u.remote_play_refresh->obtained_at);w.opt_time(u.remote_play_refresh->expires_at);}
    w.u8(u.region?1:0);if(u.region&&(!w.str(u.region->country,32)||!w.str(u.region->language,32)))return false;
    const auto& x=u.context;w.opt_string(x.legal_country(),32);w.opt_string(x.locale(),16);
    auto age=x.age();w.u8(age?1:0);if(age)w.u32(static_cast<std::uint32_t>(*age));
    w.opt_bool(x.is_child());w.opt_time(x.issued_at());
    w.u8(u.device?1:0);if(u.device&&!w.str(u.device->view(),48))return false;
    w.opt_time(u.npsso_obtained_at);w.opt_time(u.npsso_expires_at);return true;
  }
  static auto read_signin(R& r)->std::optional<SignIn>{
    std::uint64_t account{};std::string online,npsso;
    if(!r.u64(account)||account==0||!r.str(online,256)||!r.str(npsso,4096)||npsso.empty()){wipe(npsso);return std::nullopt;}
    SignIn u{libchiaking::AccountId{account},std::move(online),chiaki_users::Npsso(std::string_view(npsso))};wipe(npsso);
    std::uint8_t has;
    if(!r.u8(has)||has>1)return std::nullopt;
    if(has){std::string token;Time expires;std::optional<Time> obtained;if(!r.str(token,8192)||!r.time(expires)||!r.opt_time(obtained)){wipe(token);return std::nullopt;}u.store.emplace(chiaki_users::AppToken(std::string_view(token)),expires,obtained);wipe(token);}
    if(!r.u8(has)||has>1)return std::nullopt;
    if(has){std::string token;std::optional<Time> obtained,expires;if(!r.str(token,8192)||!r.opt_time(obtained)||!r.opt_time(expires)){wipe(token);return std::nullopt;}u.store_refresh.emplace(chiaki_users::AppRefreshToken(std::string_view(token)),obtained,expires);wipe(token);}
    if(!r.u8(has)||has>1)return std::nullopt;
    if(has){std::string token;Time expires;std::optional<Time> obtained;if(!r.str(token,8192)||!r.time(expires)||!r.opt_time(obtained)){wipe(token);return std::nullopt;}u.remote_play.emplace(chiaki_users::BearerToken(std::string_view(token)),expires,obtained);wipe(token);}
    if(!r.u8(has)||has>1)return std::nullopt;
    if(has){std::string token;std::optional<Time> obtained,expires;if(!r.str(token,8192)||!r.opt_time(obtained)||!r.opt_time(expires)){wipe(token);return std::nullopt;}u.remote_play_refresh.emplace(chiaki_users::RemotePlayRefreshToken(std::string_view(token)),obtained,expires);wipe(token);}
    if(!r.u8(has)||has>1)return std::nullopt;
    if(has){chiaki_users::Region region;if(!r.str(region.country,32)||!r.str(region.language,32))return std::nullopt;u.region=std::move(region);}
    chiaki_users::AccountContext::Stated stated;
    if(!r.opt_string(stated.legal_country,32)||!r.opt_string(stated.locale,16))return std::nullopt;
    if(!r.u8(has)||has>1)return std::nullopt;
    if(has){std::uint32_t age;if(!r.u32(age)||age>150)return std::nullopt;stated.age=static_cast<std::int64_t>(age);}
    if(!r.opt_bool(stated.is_child)||!r.opt_time(stated.issued_at))return std::nullopt;
    u.context=chiaki_users::AccountContext::stating(stated);
    if(!r.u8(has)||has>1)return std::nullopt;
    if(has){std::string id;if(!r.str(id,48))return std::nullopt;auto parsed=chiaki_users::DeviceId::parse(id);wipe(id);if(!parsed)return std::nullopt;u.device.emplace(std::move(*parsed));}
    if(!r.opt_time(u.npsso_obtained_at)||!r.opt_time(u.npsso_expires_at))return std::nullopt;
    return u;
  }
  auto load_unlocked()->libchiaking::Expected<std::pair<std::vector<SignIn>,std::vector<Home>>,Error>{
    std::vector<std::byte> bytes;bool found=false;
    if(!keystore::get("psn_credentials_v1",bytes,found))return libchiaking::unexpected(Error::unavailable);
    if(!found)return std::pair<std::vector<SignIn>,std::vector<Home>>{};
    R r{bytes};std::uint8_t version;std::uint32_t count;
    if(!r.u8(version)||version!=1||!r.u32(count)||count>256){wipe(bytes);return libchiaking::unexpected(Error::unavailable);}
    std::vector<SignIn> signins;signins.reserve(count);
    for(std::uint32_t i=0;i<count;++i){auto user=read_signin(r);if(!user){wipe(bytes);return libchiaking::unexpected(Error::unavailable);}signins.push_back(std::move(*user));}
    if(!r.u32(count)||count>256){wipe(bytes);return libchiaking::unexpected(Error::unavailable);}
    std::vector<Home> homes;homes.reserve(count);
    for(std::uint32_t i=0;i<count;++i){std::uint64_t id;std::string name;if(!r.u64(id)||id==0||!r.str(name,256)){wipe(bytes);return libchiaking::unexpected(Error::unavailable);}homes.push_back(Home{libchiaking::AccountId{id},std::move(name)});}
    const bool valid=r.p==bytes.size();wipe(bytes);if(!valid)return libchiaking::unexpected(Error::unavailable);
    return std::pair<std::vector<SignIn>,std::vector<Home>>{std::move(signins),std::move(homes)};
  }
  auto save_unlocked(const std::vector<SignIn>& signins,const std::vector<Home>& homes)->libchiaking::Expected<void,Error>{
    if(signins.size()>256||homes.size()>256)return libchiaking::unexpected(Error::unavailable);
    W w;w.u8(1);w.u32(static_cast<std::uint32_t>(signins.size()));
    for(const auto& u:signins)if(!write_signin(w,u)){wipe(w.b);return libchiaking::unexpected(Error::unavailable);}
    w.u32(static_cast<std::uint32_t>(homes.size()));
    for(const auto& u:homes){w.u64(u.account.value());if(!w.str(u.name,256)){wipe(w.b);return libchiaking::unexpected(Error::unavailable);}}
    const bool ok=keystore::put("psn_credentials_v1",w.b);wipe(w.b);
    if(!ok)return libchiaking::unexpected(Error::unavailable);return {};
  }
 public:
  auto load_saved_users()->libchiaking::Expected<std::vector<SignIn>,Error> override {std::lock_guard lock(mutex_);auto data=load_unlocked();if(!data)return libchiaking::unexpected(Error::unavailable);return std::move(data->first);}
  auto load_home_users()->libchiaking::Expected<std::vector<Home>,Error> override {std::lock_guard lock(mutex_);auto data=load_unlocked();if(!data)return libchiaking::unexpected(Error::unavailable);return std::move(data->second);}
  auto save(const SignIn& user)->libchiaking::Expected<void,Error> override {
    std::lock_guard lock(mutex_);auto data=load_unlocked();if(!data)return libchiaking::unexpected(Error::unavailable);
    auto& signins=data->first;auto& homes=data->second;
    auto it=std::ranges::find(signins,user.account,&SignIn::account);if(it==signins.end())signins.push_back(user.clone());else *it=user.clone();
    std::erase_if(homes,[&](const Home& h){return h.account==user.account;});return save_unlocked(signins,homes);
  }
  auto save(const Home& user)->libchiaking::Expected<void,Error> override {
    std::lock_guard lock(mutex_);auto data=load_unlocked();if(!data)return libchiaking::unexpected(Error::unavailable);
    auto& signins=data->first;auto& homes=data->second;
    std::erase_if(signins,[&](const SignIn& u){return u.account==user.account;});
    auto it=std::ranges::find(homes,user.account,&Home::account);if(it==homes.end())homes.push_back(user);else *it=user;
    return save_unlocked(signins,homes);
  }
  auto remove(libchiaking::AccountId account)->libchiaking::Expected<void,Error> override {
    std::lock_guard lock(mutex_);auto data=load_unlocked();if(!data)return libchiaking::unexpected(Error::unavailable);
    std::erase_if(data->first,[&](const SignIn& u){return u.account==account;});
    std::erase_if(data->second,[&](const Home& h){return h.account==account;});return save_unlocked(data->first,data->second);
  }
 private: std::mutex mutex_;
};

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
  AndroidCredentialStore credentials;
  AndroidConsoleStore consoles;
  libchiaking::testing::InMemoryRecordStore records{threading};
  MemoryDatacenterStore datacenters;
  AndroidDeviceStore devices;
};

AndroidRuntime::AndroidRuntime() : state_(std::make_unique<State>()) {
  auto opened = libchiaking::ChiakiNg::open(
      state_->platform,
      libchiaking::ChiakiNg::Stores{
          state_->credentials, state_->consoles, state_->datacenters, &state_->devices,
          state_->records},
      libchiaking::ChiakiNg::Settings{
          .stun_servers = {"stun.l.google.com:19302", "stun.cloudflare.com:3478"}});
  if (!opened) {
    status_ = opened.error() == libchiaking::ChiakiNg::Missing::http
                  ? "Chiaki-ng startup failed: HTTP provider unavailable."
                  : "Chiaki-ng startup failed: cryptography provider unavailable.";
    return;
  }
  engine_.emplace(std::move(*opened));

  const auto users = engine_->users().welcome_back();
  const auto consoles = engine_->consoles().remember_saved();
  if (users && !users->users.empty()) {
    // Restore a usable signed-in account first; home-only users remain a
    // fallback for local pairing workflows.
    for (const auto& user : users->users) {
      if (user && user->has_psn_account() && !user->is_off_psn()) {
        signed_in_user_ = user;
        break;
      }
    }
    if (!signed_in_user_) signed_in_user_ = users->users.front();
  }
  if (consoles && signed_in_user_) {
    for (const auto& console : consoles->consoles) {
      if (console && console->is_paired_with(*signed_in_user_)) {
        paired_console_ = console;
        break;
      }
    }
  }
  status_ = "Chiaki-ng runtime ready. OpenSSL, HTTPS, WebSocket and encrypted persistent stores are active.";
  if (!users) status_ += " User storage is unavailable.";
  if (!consoles) status_ += " Console storage is unavailable.";
}

auto AndroidRuntime::cancel_sign_in() noexcept -> void {
  std::shared_ptr<libchiaking::platform::StopSource> active;
  {
    std::lock_guard lock(sign_in_mutex_);
    active = active_sign_in_stop_;
  }
  if (active) active->request_stop();
}

auto AndroidRuntime::sign_in_with_qr(
    std::string_view correlation_id,
    std::function<void(int, std::string, std::string)> observer) -> std::string {
  if (!engine_) return "Chiaki-ng runtime is unavailable.";

  auto stop_source = std::make_shared<libchiaking::platform::StopSource>();
  {
    std::lock_guard lock(sign_in_mutex_);
    if (active_sign_in_stop_)
      return "A PlayStation sign-in or registration is already running.";
    active_sign_in_stop_ = stop_source;
  }
  QrDeadlineStop deadline{stop_source, std::chrono::minutes{5}};
  auto cleanup = [this, stop_source, &deadline](void*) {
    deadline.finish();
    std::lock_guard lock(sign_in_mutex_);
    if (active_sign_in_stop_ == stop_source) active_sign_in_stop_.reset();
  };
  std::unique_ptr<void, decltype(cleanup)> cleanup_guard(
      reinterpret_cast<void*>(1), cleanup);

  if (!device_id_) {
    auto generated = libchiaking::users::DeviceId::generate(state_->random);
    if (!generated) return "Secure PSN device ID generation failed.";
    device_id_.emplace(std::move(*generated));
  }

  const auto stop = deadline.token();
  auto result = engine_->users().sign_in_with_qr(
      *device_id_, correlation_id, stop,
      [observer](const libchiaking::users::QrSignInState& qr) {
        if (observer) observer(static_cast<int>(qr.step()),
            std::string(qr.approval_url()), std::string(qr.user_code()));
      },
      libchiaking::users::QrSignInOptions{}.device_name("Nyxian Remote"));
  if (!result) {
    if (deadline.timed_out())
      return "PlayStation sign-in timed out after 5 minutes. Check your internet connection and approve a fresh QR code.";
    if (stop.stop_requested())
      return "PlayStation sign-in was cancelled.";
    const auto& failure = result.error();
    std::string message = "PlayStation QR sign-in failed";
    if (!failure.step().empty()) message += " at " + std::string(failure.step());
    message += ": " + std::string(failure.cause()) + " [" + std::string(failure.name());
    if (failure.http_status() != 0)
      message += ", HTTP " + std::to_string(failure.http_status());
    message += "].";
    if (observer) observer(4, {}, message);
    return message;
  }

  signed_in_user_ = *result;
  if (observer) observer(5, {}, "Signed in. Checking PS5 consoles on this account…");

  auto account_consoles = engine_->consoles().consoles_on_account(
      *signed_in_user_, libchiaking::consoles::Generation::ps5, stop);
  if (!account_consoles) {
    if (deadline.timed_out())
      return "PSN sign-in succeeded, but PS5 account lookup timed out. Check your connection and retry.";
    if (stop.stop_requested()) return "PS5 account lookup was cancelled.";
    const auto& failure = account_consoles.error();
    std::string message = "PSN sign-in succeeded, but PS5 account lookup failed.";
    if (failure.http_status != 0)
      message += " PlayStation HTTP status: " + std::to_string(failure.http_status) + ".";
    message += " PSN detail: " + psnUnansweredText(failure) + ".";
    if (failure.http_status != 0)
      message += " HTTP " + std::to_string(failure.http_status) + ".";
    if (observer) observer(4, {}, message);
    return message;
  }

  std::size_t eligible = 0;
  std::string last_failure;
  auto attempt_pair = [&](const auto& console) -> bool {
    if (!console.remote_play_enabled()) return false;
    ++eligible;
    if (stop.stop_requested()) return false;
    if (observer) observer(6, {}, "PS5 found. Pairing securely through PlayStation Network…");
    AndroidInternetPairingWatcher watcher{observer};
    auto paired = engine_->consoles().pair_over_the_internet(
        *signed_in_user_, console, &watcher, stop);
    if (paired) {
      paired_console_ = *paired;
      if (observer) observer(7, {}, "PlayStation Network pairing completed successfully.");
      return true;
    }
    last_failure = pairingFailureText(paired.error());
    return false;
  };

  std::string selected_uid;
  {
    std::lock_guard lock(selected_psn_console_mutex_);
    selected_uid = selected_psn_console_uid_;
  }

  // A remembered console is only a preference, not a hard registration
  // requirement. PSN can return a different device list after account changes,
  // console resets, or a previous pairing. Never let a stale selection block
  // registration of another eligible PS5 on the signed-in account.
  bool selected_was_attempted = false;
  if (!selected_uid.empty()) {
    auto selected = std::find_if(account_consoles->begin(), account_consoles->end(),
        [&selected_uid](const auto& console) {
          return console.device_uid().text() == selected_uid;
        });
    if (selected == account_consoles->end()) {
      std::lock_guard lock(selected_psn_console_mutex_);
      if (selected_psn_console_uid_ == selected_uid)
        selected_psn_console_uid_.clear();
    } else if (selected->remote_play_enabled()) {
      selected_was_attempted = true;
      if (attempt_pair(*selected)) {
        const std::string console_name = paired_console_->name();
        return "PS5 successfully paired through PlayStation Network" +
            (console_name.empty() ? std::string(".") : ": " + console_name + ".");
      }
      if (deadline.timed_out())
        return "PSN sign-in succeeded, but registration of the selected PS5 timed out after 5 minutes.";
      if (stop.stop_requested()) return "Internet registration was cancelled.";
      // Continue through the remaining account consoles. A single failed
      // registration must not prevent another eligible PS5 from pairing.
    }
  }

  for (const auto& console : *account_consoles) {
    if (selected_was_attempted && console.device_uid().text() == selected_uid)
      continue;
    if (attempt_pair(console)) {
      const std::string console_name = paired_console_->name();
      return "PS5 successfully paired through PlayStation Network" +
          (console_name.empty() ? std::string(".") : ": " + console_name + ".");
    }
    if (deadline.timed_out() || stop.stop_requested()) break;
  }

  if (deadline.timed_out())
    return "PSN sign-in succeeded, but internet registration timed out after 5 minutes. Check that the PS5 is online and retry.";
  if (stop.stop_requested()) return "Internet registration was cancelled.";
  if (eligible == 0) {
    const std::string message = account_consoles->empty()
        ? "No PS5 is registered to this PlayStation Network account."
        : "No PS5 with Remote Play enabled was found. Enable Remote Play on your console.";
    if (observer) observer(4, {}, message);
    return message;
  }
  const std::string message = "PSN sign-in and console discovery succeeded, but internet registration failed: "
      + last_failure + ".";
  if (observer) observer(4, {}, message);
  return message;
}

auto AndroidRuntime::select_psn_console(std::string_view device_uid) -> bool {
  const auto parsed = libchiaking::consoles::DeviceUid::parse(device_uid);
  std::lock_guard lock(selected_psn_console_mutex_);
  if (!parsed) {
    selected_psn_console_uid_.clear();
    return false;
  }
  selected_psn_console_uid_ = parsed->text();
  return true;
}

auto AndroidRuntime::find_my_ps5() -> std::string {
  if (!engine_) return "Chiaki-ng runtime is unavailable.";
  if (!signed_in_user_ || !signed_in_user_->has_psn_account() ||
      signed_in_user_->is_off_psn())
    return "PSN_SIGN_IN_REQUIRED";

  auto stop_source = std::make_shared<libchiaking::platform::StopSource>();
  QrDeadlineStop deadline{stop_source, std::chrono::seconds{60}};
  auto consoles = engine_->consoles().consoles_on_account(
      *signed_in_user_, libchiaking::consoles::Generation::ps5, deadline.token());
  if (!consoles) {
    if (deadline.timed_out()) return "PSN_LOOKUP_TIMEOUT";
    const auto& failure = consoles.error();
    return "PSN_LOOKUP_FAILED\nHTTP=" + std::to_string(failure.http_status) +
        "\nREASON=" + std::to_string(static_cast<unsigned>(failure.reason)) +
        "\nDETAIL=" + psnUnansweredText(failure);
  }
  if (consoles->empty()) return "NO_PSN_CONSOLE";

  // Prefer a PS5 that can actually be registered for Remote Play instead of
  // reporting a disabled console when another account console is ready.
  auto selected = std::find_if(consoles->begin(), consoles->end(),
      [](const auto& console) { return console.remote_play_enabled(); });
  if (selected == consoles->end()) selected = consoles->begin();

  const std::string name = selected->name().empty()
      ? "PlayStation 5" : selected->name();
  return "FOUND_PSN\nNAME=" + name + "\nID=" +
      selected->device_uid().text() + "\nREMOTE_PLAY=" +
      (selected->remote_play_enabled() ? "1" : "0") +
      "\nCOUNT=" + std::to_string(consoles->size());
}

auto AndroidRuntime::pair_at_home(std::string_view host_text, std::string_view pin_text) -> std::string {
  if (!engine_) return "Chiaki-ng runtime is unavailable.";
  if (!signed_in_user_) return "Sign in to PlayStation Network first.";
  auto host = libchiaking::consoles::Host::create(
      host_text, libchiaking::consoles::Generation::ps5);
  if (!host) return "Enter a valid PS5 address.";
  auto pin = libchiaking::consoles::PairingPin::parse(pin_text);
  if (!pin) return "The PS5 registration PIN must contain exactly 8 digits.";
  auto paired = engine_->consoles().pair_at_home(
      *signed_in_user_, *host, libchiaking::consoles::Generation::ps5,
      std::move(*pin), libchiaking::platform::StopToken{});
  if (!paired) {
    return "PS5 pairing failed (Chiaki error " +
        std::to_string(static_cast<unsigned>(paired.error().reason)) + ").";
  }
  paired_console_ = *paired;
  return "PS5 successfully paired. Pairing keys are encrypted and saved on this device.";
}

auto AndroidRuntime::start_remote_play(ANativeWindow* window, std::uint32_t height, std::uint32_t fps, std::uint32_t bitrate_kbps, bool over_internet, bool audio_enabled, bool reconnect_after_drop, std::uint32_t audio_buffer_ms) -> std::string {
  if (!engine_) return "Chiaki-ng runtime is unavailable.";
  if (!signed_in_user_) return "Sign in to PlayStation Network first.";
  if (!paired_console_) return "Pair this PS5 before starting Remote Play.";
  if (!window) return "The video surface is not ready. Reopen the app and try again.";
  if (session_ && session_->state() != libchiaking::play::SessionState::ended)
    return "A Remote Play session is already active.";
  session_.reset();
  session_events_ = std::make_unique<AndroidSessionEvents>();
  media_sink_ = std::make_unique<AndroidMediaSink>(window, audio_enabled, audio_buffer_ms);
  auto picture = libchiaking::play::PictureRequest::create(
      height, fps, bitrate_kbps, libchiaking::media::VideoCodec::h264);
  if (!picture) {
    media_sink_.reset();
    session_events_.reset();
    return "Invalid stream quality selection.";
  }
  libchiaking::play::Preferences preferences;
  preferences.picture = *picture;
  preferences.reconnect_after_drop = reconnect_after_drop;
  auto started = over_internet
      ? engine_->play().start_over_internet(
            signed_in_user_, paired_console_, preferences,
            *media_sink_, *session_events_)
      : engine_->play().start_on_console(
            signed_in_user_, paired_console_, preferences,
            *media_sink_, *session_events_);
  if (!started) {
    media_sink_.reset();
    session_events_.reset();
    return over_internet
        ? "Remote Play over the internet could not start. Check PSN sign-in, console availability and Remote Play settings."
        : "Remote Play could not start. Verify the PS5 is awake, paired and on the same network.";
  }
  session_ = *started;
  return over_internet
      ? "Internet Remote Play connection started. Waiting for the PS5 video stream…"
      : "Local Remote Play connection started. Waiting for the PS5 video stream…";
}

auto AndroidRuntime::session_status() const -> std::string {
  if (!session_events_) return session_ ? "Remote Play session is active." : "Remote Play is disconnected.";
  return session_events_->status();
}

auto AndroidRuntime::send_controller_state(
    std::size_t seat, const libchiaking::controllers::ControllerState& state) -> bool {
  if (!session_ || session_->state() != libchiaking::play::SessionState::playing)
    return false;
  const auto number = libchiaking::controllers::SeatNumber::create(seat);
  if (!number) return false;
  auto sent = session_->controllers().send(*number, state);
  return static_cast<bool>(sent);
}

auto AndroidRuntime::add_local_player(std::string_view account_id) -> std::string {
  if (!session_ || session_->state() != libchiaking::play::SessionState::playing)
    return "Start Remote Play and wait for the stream before adding Player 2.";
  auto account = libchiaking::AccountId::parse(account_id);
  if (!account || account->value() == 0)
    return "Enter Player 2's valid numeric PSN Account ID.";
  const auto seat = libchiaking::controllers::SeatNumber::create(1);
  if (!seat) return "Player 2 seat is unavailable.";
  auto added = session_->seats().add_player(
      *seat, libchiaking::controllers::ControllerKind::dualsense, *account);
  if (!added)
    return "Could not add Player 2 (input refusal " +
        std::to_string(static_cast<unsigned>(added.error())) + ").";
  return "Player 2 join requested. Connect the second controller. The PS5 may ask for that account's console passcode.";
}

auto AndroidRuntime::enter_seat_passcode(
    std::size_t seat_index, std::string_view passcode) -> std::string {
  if (!session_ || session_->state() != libchiaking::play::SessionState::playing)
    return "No active Remote Play session.";
  const auto seat = libchiaking::controllers::SeatNumber::create(seat_index);
  auto code = libchiaking::play::AccessCode::parse(passcode);
  if (!seat || !code) return "Enter exactly four digits.";
  auto queued = session_->seats().enter_passcode(*seat, std::move(*code));
  return queued ? "Player 2 passcode submitted."
                : "The PS5 rejected the passcode request.";
}

auto AndroidRuntime::is_player_seat_ready(std::size_t seat_index) const -> bool {
  if (!session_ || session_->state() != libchiaking::play::SessionState::playing)
    return false;
  const auto seat = libchiaking::controllers::SeatNumber::create(seat_index);
  if (!seat) return false;
  return session_->seats().seat(*seat).state() == libchiaking::play::SeatState::playing;
}

auto AndroidRuntime::stop_remote_play() -> std::string {
  stop_watch_party();
  if (session_) {
    session_->leave(libchiaking::play::Leave::disconnect);
    session_.reset();
  }
  media_sink_.reset();
  session_events_.reset();
  return "Remote Play disconnected.";
}

auto AndroidRuntime::start_watch_party() -> std::string {
  if (!engine_ || !session_) return "Start Remote Play before starting a Watch Party.";
  if (session_->state() != libchiaking::play::SessionState::playing)
    return "Wait until Remote Play is connected before sharing.";
  if (watch_session_ && watch_observer_ && watch_observer_->ended()) {
    watch_session_.reset();
    watch_observer_.reset();
  }
  if (watch_session_) return "A Watch Party is already active.";
  auto kakusan = engine_->kakusan();
  if (!kakusan) return "Watch Party could not initialise: " +
      std::string(libchiaking::kakusan::Kakusan::name(kakusan.error()));
  auto rules = libchiaking::kakusan::SharingRules::create(2, 1);
  if (!rules) return "Could not configure two-player Watch Party seats.";
  watch_observer_ = std::make_unique<AndroidWatchPartyObserver>();
  auto shared = kakusan->share(session_->share(), *rules, *watch_observer_);
  if (!shared) {
    watch_observer_.reset();
    return "Watch Party could not start: " + std::string(shared.error().name());
  }
  watch_session_ = std::move(*shared);
  return "Watch Party started. Preparing a secure peer-to-peer stream…";
}

auto AndroidRuntime::invite_watch_party_guest() -> std::string {
  if (!watch_session_ || !watch_observer_)
    return "Start a Watch Party first.";
  if (!watch_observer_->stream_ready())
    return "Wait until the Watch Party stream is ready, then create the invite.";
  auto invited = watch_session_->invite_player();
  if (!invited) return "Could not create invite: " + std::string(invited.error().name());
  return "Invite requested. Tap COPY INVITE in a moment.";
}

auto AndroidRuntime::accept_watch_party_reply(std::string_view reply) -> std::string {
  if (!watch_session_) return "Start a Watch Party and create an invite first.";
  auto accepted = watch_session_->accept_reply(reply);
  if (!accepted) return "Guest reply rejected: " + std::string(accepted.error().name());
  return "Guest reply accepted. Confirm the four-digit verification codes with each other.";
}

auto AndroidRuntime::verify_watch_party_guest(std::string_view code) -> std::string {
  if (!watch_session_ || !watch_observer_) return "No Watch Party is active.";
  auto guest = watch_observer_->latest_guest();
  if (!guest) return "No guest is ready for verification yet. Paste their reply first.";
  auto parsed = libchiaking::kakusan::VerificationCode::parse(code);
  if (!parsed) return "Enter the four-digit code shown by the guest.";
  auto verified = watch_session_->verify(*guest, *parsed);
  if (!verified) return "Verification request failed: " + std::string(verified.error().name());
  return "Verification submitted. Waiting for guest confirmation.";
}

auto AndroidRuntime::give_watch_party_guest_seat(std::string_view account_id) -> std::string {
  if (!watch_session_ || !watch_observer_) return "No Watch Party is active.";
  auto guest = watch_observer_->latest_guest();
  if (!guest) return "Accept a guest reply before assigning a seat.";
  auto account = libchiaking::AccountId::parse(account_id);
  if (!account || account->value() == 0)
    return "Enter the guest's valid numeric PSN Account ID.";
  libchiaking::kakusan::GuestSeating seating;
  seating.as = *account;
  seating.preferred = libchiaking::controllers::SeatNumber::create(1);
  auto seated = watch_session_->give_seat(*guest, seating);
  if (!seated) return "Could not assign Player 2: " + std::string(seated.error().name());
  return "Player 2 seat requested. Waiting for the PS5 to accept the guest.";
}

auto AndroidRuntime::watch_party_text() const -> std::string {
  return watch_observer_ ? watch_observer_->text() : "No Watch Party is active.";
}

auto AndroidRuntime::find_psn_chat(std::string_view peer_account_id) -> std::string {
  if (!engine_ || !signed_in_user_) return "Sign in to PSN before opening PSN chat.";
  auto peer = libchiaking::AccountId::parse(peer_account_id);
  if (!peer || peer->value() == 0) return "Enter a valid numeric PSN Account ID for the other participant.";
  auto listed = engine_->messages().conversations(*signed_in_user_, libchiaking::platform::StopToken{});
  if (!listed) return "Could not load PSN conversations. Check sign-in and network, then retry.";
  for (const auto& conversation : *listed) {
    for (const auto& member : conversation.members) {
      if (member.account_id == peer->decimal()) {
        chat_group_id_ = conversation.group_id;
        chat_thread_id_ = conversation.thread_id;
        return "PSN chat connected with " + (member.online_id.empty() ? peer->decimal() : member.online_id) + ".";
      }
    }
  }
  return "No existing PSN conversation found for that account. Create a PSN conversation first, then retry.";
}

auto AndroidRuntime::send_psn_chat(std::string_view text) -> std::string {
  if (!engine_ || !signed_in_user_) return "Sign in to PSN before sending chat messages.";
  if (chat_group_id_.empty() || chat_thread_id_.empty()) return "Connect a PSN conversation first.";
  auto sent = engine_->messages().send(*signed_in_user_, chat_group_id_, chat_thread_id_, text, libchiaking::platform::StopToken{});
  if (!sent) return "PSN did not send the message. Check connection and try again.";
  return "Sent: " + sent->text;
}

auto AndroidRuntime::read_psn_chat() -> std::string {
  if (!engine_ || !signed_in_user_) return "Sign in to PSN before reading chat.";
  if (chat_group_id_.empty() || chat_thread_id_.empty()) return "Connect a PSN conversation first.";
  auto thread = engine_->messages().thread(*signed_in_user_, chat_group_id_, chat_thread_id_, {}, libchiaking::platform::StopToken{});
  if (!thread) return "PSN chat refresh failed. Check your connection.";
  if (thread->messages.empty()) return "No messages yet.";
  // Keep a useful recent transcript in the overlay instead of replacing it
  // with only the newest message on every poll.
  constexpr std::size_t visible_messages = 20;
  const auto first = thread->messages.size() > visible_messages
      ? thread->messages.size() - visible_messages : 0;
  std::string transcript;
  for (std::size_t i = first; i < thread->messages.size(); ++i) {
    const auto& message = thread->messages[i];
    if (message.kind != libchiaking::messages::ChatMessage::Kind::text ||
        message.text.empty()) continue;
    if (!transcript.empty()) transcript += "\n";
    transcript += message.from_user ? "You: "
        : (message.sender.empty() ? "Guest: " : message.sender + ": ");
    transcript += message.text;
  }
  return transcript.empty() ? "No text messages yet." : transcript;
}

auto AndroidRuntime::stop_watch_party() -> std::string {
  if (watch_session_) {
    watch_session_->stop_sharing();
    watch_session_.reset();
  }
  watch_observer_.reset();
  return "Watch Party stopped.";
}

AndroidRuntime::~AndroidRuntime() = default;

auto initialize_runtime() -> AndroidRuntime& {
  static AndroidRuntime runtime;
  return runtime;
}

}  // namespace nyxian::android

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeInitialize(
    JNIEnv* env, jclass, jobject context) {
  try {
    if (!nyxian::android::keystore::initialize(env, context))
      return env->NewStringUTF("Android Keystore bridge initialization failed.");
    const auto& status = nyxian::android::initialize_runtime().status();
    return env->NewStringUTF(status.c_str());
  } catch (const std::exception& error) {
    const std::string message = std::string("Chiaki-ng native startup exception: ") + error.what();
    return env->NewStringUTF(message.c_str());
  } catch (...) {
    return env->NewStringUTF("Chiaki-ng native startup failed with an unknown exception.");
  }
}


extern "C" JNIEXPORT jboolean JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeHasPairedConsole(
    JNIEnv*, jobject) {
  return nyxian::android::initialize_runtime().has_paired_console()
      ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT void JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeCancelSignInQr(
    JNIEnv*, jobject) {
  nyxian::android::initialize_runtime().cancel_sign_in();
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeFindMyPs5(
    JNIEnv* env, jobject) {
  try {
    const auto result = nyxian::android::initialize_runtime().find_my_ps5();
    return env->NewStringUTF(result.c_str());
  } catch (const std::exception& error) {
    const std::string message = std::string("PSN console discovery failed: ") + error.what();
    return env->NewStringUTF(message.c_str());
  } catch (...) {
    return env->NewStringUTF("PSN console discovery failed with an unknown error.");
  }
}

extern "C" JNIEXPORT jboolean JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeSelectPsnConsole(
    JNIEnv* env, jobject, jstring device_uid) {
  if (!device_uid) return JNI_FALSE;
  const char* chars = env->GetStringUTFChars(device_uid, nullptr);
  if (!chars) return JNI_FALSE;
  const std::string value{chars};
  env->ReleaseStringUTFChars(device_uid, chars);
  return nyxian::android::initialize_runtime().select_psn_console(value)
      ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativePairAtHome(
    JNIEnv* env, jobject, jstring host, jstring pin) {
  const char* host_chars = env->GetStringUTFChars(host, nullptr);
  const char* pin_chars = env->GetStringUTFChars(pin, nullptr);
  if (!host_chars || !pin_chars) {
    if (host_chars) env->ReleaseStringUTFChars(host, host_chars);
    if (pin_chars) env->ReleaseStringUTFChars(pin, pin_chars);
    return env->NewStringUTF("Could not read pairing details.");
  }
  const std::string host_text{host_chars};
  const std::string pin_text{pin_chars};
  env->ReleaseStringUTFChars(host, host_chars);
  env->ReleaseStringUTFChars(pin, pin_chars);
  const auto result = nyxian::android::initialize_runtime().pair_at_home(host_text, pin_text);
  return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeSignInWithQr(
    JNIEnv* env, jobject activity, jstring correlation_id) {
  const char* chars = env->GetStringUTFChars(correlation_id, nullptr);
  if (!chars) return env->NewStringUTF("Could not read sign-in request.");
  const std::string correlation{chars};
  env->ReleaseStringUTFChars(correlation_id, chars);
  JavaVM* vm = nullptr;
  if (env->GetJavaVM(&vm) != JNI_OK || !vm)
    return env->NewStringUTF("Could not attach the PlayStation sign-in callback to Android.");
  jclass activity_class = env->GetObjectClass(activity);
  jmethodID callback = env->GetMethodID(activity_class, "onQrState",
      "(ILjava/lang/String;Ljava/lang/String;)V");
  if (!callback) {
    env->DeleteLocalRef(activity_class);
    return env->NewStringUTF("QR sign-in UI callback is unavailable.");
  }
  jobject activity_global = env->NewGlobalRef(activity);
  env->DeleteLocalRef(activity_class);
  if (!activity_global)
    return env->NewStringUTF("Could not retain the PlayStation sign-in screen.");

  std::string result;
  try {
    result = nyxian::android::initialize_runtime().sign_in_with_qr(
        correlation, [vm, activity_global, callback](int step, std::string url, std::string code) {
          // Chiaki may report QR progress from an internal worker thread. JNIEnv is
          // thread-local, so never capture the caller's JNIEnv or local Activity ref.
          JNIEnv* callback_env = nullptr;
          bool attached_here = false;
          const jint state = vm->GetEnv(reinterpret_cast<void**>(&callback_env), JNI_VERSION_1_6);
          if (state == JNI_EDETACHED) {
            if (vm->AttachCurrentThread(&callback_env, nullptr) != JNI_OK) return;
            attached_here = true;
          } else if (state != JNI_OK || !callback_env) {
            return;
          }
          jstring jurl = callback_env->NewStringUTF(url.c_str());
          jstring jcode = callback_env->NewStringUTF(code.c_str());
          if (jurl && jcode) {
            callback_env->CallVoidMethod(activity_global, callback,
                static_cast<jint>(step), jurl, jcode);
            if (callback_env->ExceptionCheck()) callback_env->ExceptionClear();
          }
          if (jurl) callback_env->DeleteLocalRef(jurl);
          if (jcode) callback_env->DeleteLocalRef(jcode);
          if (attached_here) vm->DetachCurrentThread();
        });
  } catch (const std::exception& error) {
    result = std::string("PlayStation sign-in failed safely: ") + error.what();
  } catch (...) {
    result = "PlayStation sign-in failed with an unknown native error.";
  }
  env->DeleteGlobalRef(activity_global);
  return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeStartRemotePlay(
    JNIEnv* env, jobject, jobject surface, jint height, jint fps, jint bitrate_kbps, jboolean over_internet, jboolean audio_enabled, jboolean reconnect_after_drop, jint audio_buffer_ms) {
  ANativeWindow* window = ANativeWindow_fromSurface(env, surface);
  if (!window) return env->NewStringUTF("Could not access the video surface.");
  const auto result = nyxian::android::initialize_runtime().start_remote_play(
      window, static_cast<std::uint32_t>(height), static_cast<std::uint32_t>(fps),
      static_cast<std::uint32_t>(bitrate_kbps), over_internet == JNI_TRUE,
      audio_enabled == JNI_TRUE, reconnect_after_drop == JNI_TRUE,
      static_cast<std::uint32_t>(std::clamp(audio_buffer_ms, 5, 100)));
  ANativeWindow_release(window);
  return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeStopRemotePlay(
    JNIEnv* env, jobject) {
  const auto result = nyxian::android::initialize_runtime().stop_remote_play();
  return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jboolean JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeSendControllerState(
    JNIEnv*, jobject, jint seat_index, jint buttons, jint left_x, jint left_y,
    jint right_x, jint right_y, jint l2, jint r2) {
  libchiaking::controllers::ControllerState state;
  state.buttons = static_cast<std::uint32_t>(buttons);
  state.left_x = static_cast<std::int16_t>(left_x);
  state.left_y = static_cast<std::int16_t>(left_y);
  state.right_x = static_cast<std::int16_t>(right_x);
  state.right_y = static_cast<std::int16_t>(right_y);
  state.l2 = static_cast<std::uint8_t>(l2);
  state.r2 = static_cast<std::uint8_t>(r2);
  return nyxian::android::initialize_runtime().send_controller_state(
      static_cast<std::size_t>(seat_index), state) ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeEnterSeatPasscode(
    JNIEnv* env, jobject, jint seat_index, jstring passcode) {
  if (!passcode) return env->NewStringUTF("Enter exactly four digits.");
  const char* chars = env->GetStringUTFChars(passcode, nullptr);
  if (!chars) return env->NewStringUTF("Could not read the PS5 passcode.");
  const std::string value{chars};
  env->ReleaseStringUTFChars(passcode, chars);
  const auto result = nyxian::android::initialize_runtime().enter_seat_passcode(
      static_cast<std::size_t>(std::clamp(seat_index, 0, 3)), value);
  return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jboolean JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeIsPlayerSeatReady(
    JNIEnv*, jobject, jint seat_index) {
  return nyxian::android::initialize_runtime().is_player_seat_ready(
      static_cast<std::size_t>(std::clamp(seat_index, 0, 3))) ? JNI_TRUE : JNI_FALSE;
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeAddLocalPlayer(
    JNIEnv* env, jobject, jstring account_id) {
  const char* chars = env->GetStringUTFChars(account_id, nullptr);
  if (!chars) return env->NewStringUTF("Could not read Player 2 account ID.");
  const std::string account{chars};
  env->ReleaseStringUTFChars(account_id, chars);
  const auto result = nyxian::android::initialize_runtime().add_local_player(account);
  return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeStartWatchParty(
    JNIEnv* env, jobject) {
  const auto result = nyxian::android::initialize_runtime().start_watch_party();
  return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeInviteWatchPartyGuest(
    JNIEnv* env, jobject) {
  const auto result = nyxian::android::initialize_runtime().invite_watch_party_guest();
  return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeWatchPartyText(
    JNIEnv* env, jobject) {
  const auto result = nyxian::android::initialize_runtime().watch_party_text();
  return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeStopWatchParty(
    JNIEnv* env, jobject) {
  const auto result = nyxian::android::initialize_runtime().stop_watch_party();
  return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeFindPsnChat(
    JNIEnv* env, jobject, jstring peer_account_id) {
  const char* chars = env->GetStringUTFChars(peer_account_id, nullptr);
  if (!chars) return env->NewStringUTF("Could not read PSN account ID.");
  const std::string value{chars};
  env->ReleaseStringUTFChars(peer_account_id, chars);
  const auto result = nyxian::android::initialize_runtime().find_psn_chat(value);
  return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeSendPsnChat(
    JNIEnv* env, jobject, jstring message) {
  const char* chars = env->GetStringUTFChars(message, nullptr);
  if (!chars) return env->NewStringUTF("Could not read chat message.");
  const std::string value{chars};
  env->ReleaseStringUTFChars(message, chars);
  const auto result = nyxian::android::initialize_runtime().send_psn_chat(value);
  return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeReadPsnChat(
    JNIEnv* env, jobject) {
  const auto result = nyxian::android::initialize_runtime().read_psn_chat();
  return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeAcceptWatchPartyReply(
    JNIEnv* env, jobject, jstring reply) {
  const char* chars = env->GetStringUTFChars(reply, nullptr);
  if (!chars) return env->NewStringUTF("Could not read guest reply.");
  const std::string value{chars};
  env->ReleaseStringUTFChars(reply, chars);
  const auto result = nyxian::android::initialize_runtime().accept_watch_party_reply(value);
  return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeVerifyWatchPartyGuest(
    JNIEnv* env, jobject, jstring code) {
  const char* chars = env->GetStringUTFChars(code, nullptr);
  if (!chars) return env->NewStringUTF("Could not read verification code.");
  const std::string value{chars};
  env->ReleaseStringUTFChars(code, chars);
  const auto result = nyxian::android::initialize_runtime().verify_watch_party_guest(value);
  return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeGiveWatchPartyGuestSeat(
    JNIEnv* env, jobject, jstring account_id) {
  const char* chars = env->GetStringUTFChars(account_id, nullptr);
  if (!chars) return env->NewStringUTF("Could not read PSN account ID.");
  const std::string value{chars};
  env->ReleaseStringUTFChars(account_id, chars);
  const auto result = nyxian::android::initialize_runtime().give_watch_party_guest_seat(value);
  return env->NewStringUTF(result.c_str());
}

extern "C" JNIEXPORT jstring JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeSessionStatus(
    JNIEnv* env, jobject) {
  const auto result = nyxian::android::initialize_runtime().session_status();
  return env->NewStringUTF(result.c_str());
}
