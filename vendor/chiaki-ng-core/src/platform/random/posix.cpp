#define _DEFAULT_SOURCE

#include "libchiaking/platform/runtime/random_provider.hpp"

#include <algorithm>
#include <cerrno>
#include <cstddef>

#if defined(__ANDROID__)
#include <fcntl.h>
#else
#include <sys/random.h>
#endif

#include <unistd.h>

namespace libchiaking::platform {
auto SystemSecureRandom::fill_bytes(std::span<std::byte> output)
    -> Expected<void, PlatformError> {
#if defined(__ANDROID__)
  // Android's Bionic does not expose getentropy(). Read from the kernel-backed
  // urandom device instead, retrying interrupted reads.
  const int fd = ::open("/dev/urandom", O_RDONLY | O_CLOEXEC);
  if (fd < 0) return unexpected(PlatformError::io_failure);
  while (!output.empty()) {
    const auto count = ::read(fd, output.data(), output.size());
    if (count < 0 && errno == EINTR) continue;
    if (count <= 0) {
      ::close(fd);
      return unexpected(PlatformError::io_failure);
    }
    output = output.subspan(static_cast<std::size_t>(count));
  }
  ::close(fd);
#else
  constexpr std::size_t max_chunk = 256;
  while (!output.empty()) {
    const auto chunk = output.first(std::min(output.size(), max_chunk));
    if (::getentropy(chunk.data(), chunk.size()) != 0)
      return unexpected(errno == ENOMEM ? PlatformError::out_of_memory
                                        : PlatformError::io_failure);
    output = output.subspan(chunk.size());
  }
#endif
  return Expected<void, PlatformError>{};
}

}  // namespace libchiaking::platform
