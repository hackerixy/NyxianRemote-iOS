#pragma once

#include <libchiaking/detail/media/media_sink.hpp>

#include <android/native_window.h>
#include <media/NdkMediaCodec.h>

#include <cstdint>
#include <mutex>
#include <optional>
#include <string_view>

namespace nyxian::android {

/// Android MediaCodec-backed Chiaki-ng media sink.
///
/// The sink borrows no Java objects. Its ANativeWindow reference is retained
/// for the lifetime of the sink, and all MediaCodec access is serialized.
/// Session callbacks never wait for an input buffer: a full decoder is reported
/// as a dropped frame so Chiaki-ng can request recovery.
class AndroidMediaSink final : public libchiaking::media::MediaSink {
 public:
  explicit AndroidMediaSink(ANativeWindow* window);
  ~AndroidMediaSink() override;

  AndroidMediaSink(const AndroidMediaSink&) = delete;
  auto operator=(const AndroidMediaSink&) -> AndroidMediaSink& = delete;

  void on_stream_description(
      const libchiaking::media::StreamDescription& description) override;
  auto on_video(const libchiaking::media::VideoUnit& unit)
      -> libchiaking::media::VideoResult override;
  void on_video_gap() override;
  auto on_audio(const libchiaking::media::AudioUnit& unit)
      -> libchiaking::media::AudioResult override;
  void on_feedback(
      const libchiaking::controllers::ControllerFeedback& feedback) override;
  auto decoder_name() const -> std::string_view override;

 private:
  auto configure_locked(bool hevc, std::uint32_t width, std::uint32_t height,
                        std::span<const std::byte> codec_header) -> media_status_t;
  auto queue_locked(std::span<const std::byte> bytes, std::int64_t pts_us,
                    std::uint32_t flags) -> media_status_t;
  void drain_locked();

  std::mutex mutex_;
  ANativeWindow* window_{};
  AMediaCodec* codec_{};
  std::uint32_t fps_{60};
  std::uint32_t width_{};
  std::uint32_t height_{};
  bool hevc_{};
  bool have_frame_index_{};
  std::uint16_t last_frame_index_{};
  std::uint64_t unwrapped_frame_index_{};
};

}  // namespace nyxian::android
