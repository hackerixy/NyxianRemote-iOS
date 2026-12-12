#pragma once

#include <libchiaking/detail/media/media_sink.hpp>
#include <libchiaking/detail/media/audio_decoder.hpp>
#include <aaudio/AAudio.h>

#include <android/native_window.h>
#include <media/NdkMediaCodec.h>

#include <atomic>
#include <cstdint>
#include <optional>
#include <vector>
#include <mutex>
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
  explicit AndroidMediaSink(ANativeWindow* window, bool audio_enabled = true,
                            std::uint32_t audio_buffer_ms = 20);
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
  auto configure_audio_locked(const libchiaking::media::AudioFormat& format,
                              bool raw_pcm) -> bool;
  auto write_audio(const libchiaking::media::AudioDecoder::Pcm& pcm,
                   std::size_t channels) -> bool;
  static auto audio_callback(AAudioStream* stream, void* user_data,
                             void* audio_data, std::int32_t frames)
      -> aaudio_data_callback_result_t;

  std::mutex mutex_;
  ANativeWindow* window_{};
  bool audio_enabled_{true};
  std::uint32_t audio_buffer_ms_{20};
  AMediaCodec* codec_{};
  std::uint32_t fps_{60};
  std::uint32_t width_{};
  std::uint32_t height_{};
  bool hevc_{};
  bool have_frame_index_{};
  std::uint16_t last_frame_index_{};
  std::uint64_t unwrapped_frame_index_{};

  std::mutex audio_mutex_;
  std::optional<libchiaking::media::AudioDecoder> audio_decoder_;
  std::optional<libchiaking::media::AudioFormat> audio_format_;
  bool audio_raw_pcm_{};
  AAudioStream* audio_stream_{};
  static constexpr std::size_t kAudioRingSamples = 1U << 17U;
  std::vector<std::int16_t> audio_ring_ =
      std::vector<std::int16_t>(kAudioRingSamples);
  std::atomic<std::uint64_t> audio_write_{0};
  std::atomic<std::uint64_t> audio_read_{0};
};

}  // namespace nyxian::android
