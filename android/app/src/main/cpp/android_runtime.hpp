#pragma once

#include <libchiaking/chiaki_ng.hpp>
#include <libchiaking/detail/users/device_id.hpp>
#include <libchiaking/detail/users/ps_user.hpp>
#include <android/native_window.h>
#include <libchiaking/detail/consoles/console.hpp>
#include <libchiaking/detail/play/session.hpp>
#include <libchiaking/detail/controllers/controller_state.hpp>
#include <libchiaking/detail/play/access_code.hpp>
#include <libchiaking/detail/kakusan/shared_session.hpp>
#include <libchiaking/platform/runtime/stop_token.hpp>
#include <string>

#include <functional>
#include <memory>
#include <string_view>
#include <optional>
#include <mutex>
#include <string>

namespace nyxian::android {

class AndroidMediaSink;

class AndroidRuntime {
 public:
  AndroidRuntime();
  ~AndroidRuntime();

  AndroidRuntime(const AndroidRuntime&) = delete;
  auto operator=(const AndroidRuntime&) -> AndroidRuntime& = delete;

  auto status() const -> const std::string& { return status_; }
  auto has_paired_console() const noexcept -> bool { return static_cast<bool>(paired_console_); }
  auto sign_in_with_qr(std::string_view correlation_id,
      std::function<void(int, std::string, std::string)> observer) -> std::string;
  auto cancel_sign_in() noexcept -> void;
  auto find_my_ps5() -> std::string;
  auto select_psn_console(std::string_view device_uid) -> bool;
  auto pair_at_home(std::string_view host, std::string_view pin) -> std::string;
  auto start_remote_play(ANativeWindow* window, std::uint32_t height, std::uint32_t fps, std::uint32_t bitrate_kbps, bool over_internet, bool audio_enabled, bool reconnect_after_drop, std::uint32_t audio_buffer_ms) -> std::string;
  auto stop_remote_play() -> std::string;
  auto session_status() const -> std::string;
  auto send_controller_state(std::size_t seat, const libchiaking::controllers::ControllerState& state) -> bool;
  auto add_local_player(std::string_view account_id) -> std::string;
  auto enter_seat_passcode(std::size_t seat, std::string_view passcode) -> std::string;
  auto is_player_seat_ready(std::size_t seat) const -> bool;
  auto start_watch_party() -> std::string;
  auto invite_watch_party_guest() -> std::string;
  auto accept_watch_party_reply(std::string_view reply) -> std::string;
  auto verify_watch_party_guest(std::string_view code) -> std::string;
  auto give_watch_party_guest_seat(std::string_view account_id) -> std::string;
  auto watch_party_text() const -> std::string;
  auto stop_watch_party() -> std::string;
  auto find_psn_chat(std::string_view peer_account_id) -> std::string;
  auto send_psn_chat(std::string_view text) -> std::string;
  auto read_psn_chat() -> std::string;
  auto engine() -> libchiaking::ChiakiNg* {
    return engine_ ? &*engine_ : nullptr;
  }

 private:
  class State;
  std::unique_ptr<State> state_;
  std::optional<libchiaking::ChiakiNg> engine_;
  std::optional<libchiaking::users::DeviceId> device_id_;
  std::shared_ptr<libchiaking::users::PsUser> signed_in_user_;
  std::shared_ptr<libchiaking::consoles::Console> paired_console_;
  std::string selected_psn_console_uid_;
  mutable std::mutex selected_psn_console_mutex_;
  std::unique_ptr<AndroidMediaSink> media_sink_;
  class AndroidSessionEvents;
  class AndroidWatchPartyObserver;
  std::unique_ptr<AndroidSessionEvents> session_events_;
  std::shared_ptr<libchiaking::play::Session> session_;
  std::unique_ptr<AndroidWatchPartyObserver> watch_observer_;
  std::unique_ptr<libchiaking::kakusan::SharedSession> watch_session_;
  std::string status_;
  std::mutex sign_in_mutex_;
  std::shared_ptr<libchiaking::platform::StopSource> active_sign_in_stop_;
  std::string chat_group_id_;
  std::string chat_thread_id_;
};

auto initialize_runtime() -> AndroidRuntime&;

}  // namespace nyxian::android
