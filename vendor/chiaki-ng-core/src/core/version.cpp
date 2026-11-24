#include "libchiaking/version.hpp"
#include "version_config.hpp"

#include <string>

namespace libchiaking {

auto Version::current() noexcept -> Version {
  return Version{LIBCHIAKING_VERSION_MAJOR, LIBCHIAKING_VERSION_MINOR,
                 LIBCHIAKING_VERSION_PATCH, LIBCHIAKING_VERSION_PRERELEASE,
                 LIBCHIAKING_COMMIT};
}

auto Version::text() const -> std::string {
  auto formatted = std::to_string(major_) + "." +
                   std::to_string(minor_) + "." +
                   std::to_string(patch_);

  if (!prerelease_.empty()) {
    formatted += "-";
    formatted.append(prerelease_);
  }

  if (!commit_.empty()) {
    formatted += "+";
    formatted.append(commit_);
  }

  return formatted;
}

}  // namespace libchiaking
