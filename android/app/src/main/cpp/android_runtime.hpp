#pragma once

#include <libchiaking/chiaki_ng.hpp>

#include <memory>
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
  auto engine() -> libchiaking::ChiakiNg* {
    return engine_ ? &*engine_ : nullptr;
  }

 private:
  class State;
  std::unique_ptr<State> state_;
  std::optional<libchiaking::ChiakiNg> engine_;
  std::string status_;
};

auto initialize_runtime() -> AndroidRuntime&;

}  // namespace nyxian::android
