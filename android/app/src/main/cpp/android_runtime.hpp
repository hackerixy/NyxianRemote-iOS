#pragma once

#include <libchiaking/chiaki_ng.hpp>
#include <libchiaking/detail/users/device_id.hpp>
#include <libchiaking/detail/users/ps_user.hpp>
#include <string>

#include <functional>
#include <memory>
#include <string_view>
#include <optional>
#include <mutex>
#include <string>

namespace nyxian::android {

class AndroidRuntime {
 public:
  AndroidRuntime();
  ~AndroidRuntime();

  AndroidRuntime(const AndroidRuntime&) = delete;
  auto operator=(const AndroidRuntime&) -> AndroidRuntime& = delete;

  auto status() const -> const std::string& { return status_; }
  auto sign_in_with_qr(std::string_view correlation_id,
      std::function<void(int, std::string, std::string)> observer) -> std::string;
  auto pair_at_home(std::string_view host, std::string_view pin) -> std::string;
  auto engine() -> libchiaking::ChiakiNg* {
    return engine_ ? &*engine_ : nullptr;
  }

 private:
  class State;
  std::unique_ptr<State> state_;
  std::optional<libchiaking::ChiakiNg> engine_;
  std::optional<libchiaking::users::DeviceId> device_id_;
  std::shared_ptr<libchiaking::users::PsUser> signed_in_user_;
  std::string status_;
};

auto initialize_runtime() -> AndroidRuntime&;

}  // namespace nyxian::android
