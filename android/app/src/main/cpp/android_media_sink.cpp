#include "android_media_sink.hpp"

#include <android/log.h>
#include <media/NdkMediaFormat.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>

#define NYXIAN_MEDIA_TAG "NyxianMediaSink"
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, NYXIAN_MEDIA_TAG, __VA_ARGS__)
#define LOGW(...) __android_log_print(ANDROID_LOG_WARN, NYXIAN_MEDIA_TAG, __VA_ARGS__)

namespace nyxian::android {
namespace {
constexpr std::int64_t kInputTimeoutUs = 0;
constexpr std::uint32_t kCodecConfigFlag = AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG;
}

AndroidMediaSink::AndroidMediaSink(ANativeWindow* window, bool audio_enabled,
                                   std::uint32_t audio_buffer_ms)
    : window_(window), audio_enabled_(audio_enabled),
      audio_buffer_ms_(std::clamp(audio_buffer_ms, 5U, 100U)) {
  if (window_) ANativeWindow_acquire(window_);
}

AndroidMediaSink::~AndroidMediaSink() {
  {
    std::lock_guard lock(audio_mutex_);
    if (audio_stream_) {
      AAudioStream_requestStop(audio_stream_);
      AAudioStream_close(audio_stream_);
      audio_stream_ = nullptr;
    }
    audio_decoder_.reset();
    audio_format_.reset();
  }
  {
    std::lock_guard lock(mutex_);
    if (codec_) {
      AMediaCodec_stop(codec_);
      AMediaCodec_delete(codec_);
      codec_ = nullptr;
    }
    if (window_) {
      ANativeWindow_release(window_);
      window_ = nullptr;
    }
  }
}

void AndroidMediaSink::on_stream_description(
    const libchiaking::media::StreamDescription& description) {
  std::lock_guard lock(mutex_);
  if (description.picture && description.picture->max_fps > 0) {
    fps_ = std::clamp(description.picture->max_fps, 1U, 120U);
  }
  if (description.picture) {
    width_ = description.picture->width;
    height_ = description.picture->height;
    hevc_ = description.picture->codec !=
            libchiaking::media::VideoCodec::h264;
  }
  have_frame_index_ = false;
  unwrapped_frame_index_ = 0;
}

auto AndroidMediaSink::configure_locked(
    bool hevc, std::uint32_t width, std::uint32_t height,
    std::span<const std::byte> codec_header) -> media_status_t {
  if (!window_ || width == 0 || height == 0 || codec_header.empty()) {
    return AMEDIA_ERROR_INVALID_PARAMETER;
  }
  if (codec_) {
    AMediaCodec_stop(codec_);
    AMediaCodec_delete(codec_);
    codec_ = nullptr;
  }

  const char* mime = hevc ? "video/hevc" : "video/avc";
  codec_ = AMediaCodec_createDecoderByType(mime);
  if (!codec_) return AMEDIA_ERROR_UNSUPPORTED;

  AMediaFormat* format = AMediaFormat_new();
  if (!format) return AMEDIA_ERROR_UNKNOWN;
  AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_WIDTH,
                        static_cast<std::int32_t>(width));
  AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_HEIGHT,
                        static_cast<std::int32_t>(height));
  AMediaFormat_setBuffer(format, "csd-0", codec_header.data(),
                         codec_header.size());

  media_status_t status =
      AMediaCodec_configure(codec_, format, window_, nullptr, 0);
  AMediaFormat_delete(format);
  if (status == AMEDIA_OK) status = AMediaCodec_start(codec_);
  if (status != AMEDIA_OK) {
    LOGE("MediaCodec setup failed (%d), codec=%s, size=%ux%u", status,
         mime, width, height);
    AMediaCodec_delete(codec_);
    codec_ = nullptr;
    return status;
  }

  width_ = width;
  height_ = height;
  hevc_ = hevc;
  have_frame_index_ = false;
  unwrapped_frame_index_ = 0;
  return AMEDIA_OK;
}

auto AndroidMediaSink::queue_locked(std::span<const std::byte> bytes,
                                    std::int64_t pts_us,
                                    std::uint32_t flags) -> media_status_t {
  if (!codec_ || bytes.empty()) return AMEDIA_ERROR_INVALID_OBJECT;

  const ssize_t index =
      AMediaCodec_dequeueInputBuffer(codec_, kInputTimeoutUs);
  if (index < 0) return AMEDIA_ERROR_WOULD_BLOCK;

  std::size_t capacity = 0;
  std::uint8_t* input =
      AMediaCodec_getInputBuffer(codec_, static_cast<std::size_t>(index),
                                 &capacity);
  if (!input || bytes.size() > capacity) {
    AMediaCodec_queueInputBuffer(codec_, static_cast<std::size_t>(index), 0, 0,
                                 pts_us, 0);
    return AMEDIA_ERROR_MALFORMED;
  }

  std::memcpy(input, bytes.data(), bytes.size());
  const media_status_t status = AMediaCodec_queueInputBuffer(
      codec_, static_cast<std::size_t>(index), 0, bytes.size(), pts_us, flags);
  if (status == AMEDIA_OK) drain_locked();
  return status;
}

void AndroidMediaSink::drain_locked() {
  if (!codec_) return;
  AMediaCodecBufferInfo info{};
  for (;;) {
    const ssize_t index = AMediaCodec_dequeueOutputBuffer(codec_, &info, 0);
    if (index < 0) break;
    const bool render = info.size > 0;
    const media_status_t status = AMediaCodec_releaseOutputBuffer(
        codec_, static_cast<std::size_t>(index), render);
    if (status != AMEDIA_OK) LOGW("Output release failed: %d", status);
  }
}

auto AndroidMediaSink::on_video(const libchiaking::media::VideoUnit& unit)
    -> libchiaking::media::VideoResult {
  using libchiaking::media::VideoResult;
  using libchiaking::media::VideoVerdict;
  const auto& frame = unit.frame();
  const auto bytes = frame.bytes();
  if (bytes.empty()) return {VideoVerdict::dropped, AMEDIA_ERROR_MALFORMED};

  std::lock_guard lock(mutex_);
  const bool format_changed =
      unit.profile_changed() || !codec_ || unit.width() != width_ ||
      unit.height() != height_ || unit.hevc() != hevc_;
  if (format_changed) {
    const auto header = unit.profile_header();
    const media_status_t setup =
        configure_locked(unit.hevc(), unit.width(), unit.height(), header);
    if (setup != AMEDIA_OK) return {VideoVerdict::format_failed, setup};
  }

  if (frame.profile_header()) {
    const media_status_t status =
        queue_locked(bytes, 0, kCodecConfigFlag);
    return status == AMEDIA_OK
               ? VideoResult{VideoVerdict::accepted, 0}
               : VideoResult{VideoVerdict::submit_failed, status};
  }

  if (!have_frame_index_) {
    unwrapped_frame_index_ = frame.frame_index();
    have_frame_index_ = true;
  } else {
    const auto delta = static_cast<std::uint16_t>(
        frame.frame_index() - last_frame_index_);
    unwrapped_frame_index_ += delta;
  }
  last_frame_index_ = frame.frame_index();
  const std::int64_t pts_us = static_cast<std::int64_t>(
      (unwrapped_frame_index_ * 1000000ULL) / std::max(1U, fps_));

  const media_status_t status = queue_locked(
      bytes, pts_us, frame.suppress_presentation()
                         ? AMEDIACODEC_BUFFER_FLAG_DECODE_ONLY
                         : 0U);
  if (status == AMEDIA_ERROR_WOULD_BLOCK) {
    return {VideoVerdict::dropped, status};
  }
  if (status != AMEDIA_OK) return {VideoVerdict::submit_failed, status};
  return {VideoVerdict::accepted, 0};
}

void AndroidMediaSink::on_video_gap() {
  std::lock_guard lock(mutex_);
  // A gap invalidates reference continuity. Keep the decoder alive; the
  // session's recovery request will deliver a fresh reference frame.
}

auto AndroidMediaSink::configure_audio_locked(
    const libchiaking::media::AudioFormat& format, bool raw_pcm) -> bool {
  if (audio_stream_) {
    AAudioStream_requestStop(audio_stream_);
    AAudioStream_close(audio_stream_);
    audio_stream_ = nullptr;
  }

  auto created = libchiaking::media::AudioDecoder::create(format, raw_pcm);
  if (!created) {
    LOGE("Audio decoder creation failed: %d",
         static_cast<int>(created.error()));
    audio_decoder_.reset();
    audio_format_.reset();
    return false;
  }
  audio_decoder_.emplace(std::move(*created));
  audio_format_ = format;
  audio_raw_pcm_ = raw_pcm;
  audio_read_.store(0, std::memory_order_relaxed);
  audio_write_.store(0, std::memory_order_relaxed);

  AAudioStreamBuilder* builder = nullptr;
  aaudio_result_t result = AAudio_createStreamBuilder(&builder);
  if (result != AAUDIO_OK || !builder) {
    LOGE("AAudio builder creation failed: %s", AAudio_convertResultToText(result));
    audio_decoder_.reset();
    audio_format_.reset();
    return false;
  }
  AAudioStreamBuilder_setDirection(builder, AAUDIO_DIRECTION_OUTPUT);
  AAudioStreamBuilder_setFormat(builder, AAUDIO_FORMAT_PCM_I16);
  AAudioStreamBuilder_setChannelCount(builder, 2);
  AAudioStreamBuilder_setSampleRate(
      builder, static_cast<std::int32_t>(audio_decoder_->sample_rate()));
  AAudioStreamBuilder_setPerformanceMode(builder,
                                          AAUDIO_PERFORMANCE_MODE_LOW_LATENCY);
  AAudioStreamBuilder_setDataCallback(builder, &AndroidMediaSink::audio_callback,
                                      this);
  result = AAudioStreamBuilder_openStream(builder, &audio_stream_);
  AAudioStreamBuilder_delete(builder);
  if (result != AAUDIO_OK || !audio_stream_) {
    LOGE("AAudio stream open failed: %s", AAudio_convertResultToText(result));
    audio_stream_ = nullptr;
    audio_decoder_.reset();
    audio_format_.reset();
    return false;
  }
  const auto burst = AAudioStream_getFramesPerBurst(audio_stream_);
  const auto capacity = AAudioStream_getBufferCapacityInFrames(audio_stream_);
  if (burst > 0 && capacity >= burst) {
    const auto requested = static_cast<std::int32_t>(
        (audio_decoder_->sample_rate() * audio_buffer_ms_) / 1000U);
    const auto desired = std::clamp(requested, burst, capacity);
    const auto actual = AAudioStream_setBufferSizeInFrames(audio_stream_, desired);
    if (actual < 0) LOGW("AAudio buffer request failed: %s", AAudio_convertResultToText(actual));
  }
  result = AAudioStream_requestStart(audio_stream_);
  if (result != AAUDIO_OK) {
    LOGE("AAudio start failed: %s", AAudio_convertResultToText(result));
    AAudioStream_close(audio_stream_);
    audio_stream_ = nullptr;
    audio_decoder_.reset();
    audio_format_.reset();
    return false;
  }
  return true;
}

auto AndroidMediaSink::write_audio(
    const libchiaking::media::AudioDecoder::Pcm& pcm,
    std::size_t channels) -> bool {
  if (channels == 0 || pcm.size() < channels) return false;
  const std::size_t frames = pcm.size() / channels;
  auto read = audio_read_.load(std::memory_order_acquire);
  auto write = audio_write_.load(std::memory_order_relaxed);
  const std::size_t free_samples =
      kAudioRingSamples - static_cast<std::size_t>(write - read);
  // A congested audio ring must not fail the entire Remote Play session.
  // Drop this decoded audio packet and let the next packet resume playback.
  if (frames > free_samples / 2) return true;

  const auto sample = [&pcm, channels](std::size_t frame, std::size_t channel) {
    return static_cast<float>(pcm[frame * channels + channel]);
  };
  const auto clamp_sample = [](float value) {
    return static_cast<std::int16_t>(std::clamp(
        value, static_cast<float>(std::numeric_limits<std::int16_t>::min()),
        static_cast<float>(std::numeric_limits<std::int16_t>::max())));
  };

  for (std::size_t i = 0; i < frames; ++i) {
    float left = sample(i, 0);
    float right = channels > 1 ? sample(i, 1) : left;
    if (channels >= 3) {
      const float center = sample(i, 2) * 0.70710678F;
      left += center;
      right += center;
    }
    if (channels >= 4) {
      const float lfe = sample(i, 3) * 0.25F;
      left += lfe;
      right += lfe;
    }
    if (channels == 6 || channels == 8) {
      left += sample(i, 4) * 0.5F;
      right += sample(i, 5) * 0.5F;
      if (channels == 8) {
        left += sample(i, 6) * 0.5F;
        right += sample(i, 7) * 0.5F;
      }
    } else if (channels == 12) {
      left += sample(i, 4) * 0.5F + sample(i, 6) * 0.5F;
      right += sample(i, 5) * 0.5F + sample(i, 7) * 0.5F;
      left += sample(i, 8) * 0.25F + sample(i, 10) * 0.25F;
      right += sample(i, 9) * 0.25F + sample(i, 11) * 0.25F;
    }
    audio_ring_[write % kAudioRingSamples] = clamp_sample(left);
    audio_ring_[(write + 1) % kAudioRingSamples] = clamp_sample(right);
    write += 2;
  }
  audio_write_.store(write, std::memory_order_release);
  return true;
}

auto AndroidMediaSink::audio_callback(AAudioStream* stream, void* user_data,
                                      void* audio_data, std::int32_t frames)
    -> aaudio_data_callback_result_t {
  (void)stream;
  auto* self = static_cast<AndroidMediaSink*>(user_data);
  auto* output = static_cast<std::int16_t*>(audio_data);
  const std::uint64_t read = self->audio_read_.load(std::memory_order_relaxed);
  const std::uint64_t write = self->audio_write_.load(std::memory_order_acquire);
  const std::size_t requested = static_cast<std::size_t>(frames) * 2;
  const std::size_t available =
      static_cast<std::size_t>(std::min<std::uint64_t>(write - read, requested));
  for (std::size_t i = 0; i < available; ++i) {
    output[i] = self->audio_ring_[(read + i) % kAudioRingSamples];
  }
  if (available < requested) {
    std::memset(output + available, 0,
                (requested - available) * sizeof(std::int16_t));
  }
  self->audio_read_.store(read + available, std::memory_order_release);
  return AAUDIO_CALLBACK_RESULT_CONTINUE;
}

auto AndroidMediaSink::on_audio(const libchiaking::media::AudioUnit& unit)
    -> libchiaking::media::AudioResult {
  if (!audio_enabled_)
    return {libchiaking::media::AudioVerdict::accepted, 0};
  std::lock_guard lock(audio_mutex_);
  if (unit.kind == libchiaking::media::AudioUnit::Kind::format ||
      !audio_decoder_ || !audio_format_ || *audio_format_ != unit.format ||
      audio_raw_pcm_ != unit.raw_pcm) {
    if (!configure_audio_locked(unit.format, unit.raw_pcm)) {
      return {libchiaking::media::AudioVerdict::failed,
              AMEDIA_ERROR_UNSUPPORTED};
    }
    if (unit.kind == libchiaking::media::AudioUnit::Kind::format) {
      return {libchiaking::media::AudioVerdict::accepted, 0};
    }
  }
  if (unit.kind == libchiaking::media::AudioUnit::Kind::format) {
    return {libchiaking::media::AudioVerdict::accepted, 0};
  }

  const auto packet = std::span<const std::byte>(unit.bytes.data(),
                                                 unit.bytes.size());
  auto decoded = audio_decoder_->decode(packet);
  if (!decoded) {
    LOGW("Audio packet decode failed: %d",
         static_cast<int>(decoded.error()));
    return {libchiaking::media::AudioVerdict::failed,
            static_cast<int>(decoded.error())};
  }
  if (!write_audio(*decoded, audio_decoder_->output_channels())) {
    return {libchiaking::media::AudioVerdict::failed,
            AMEDIA_ERROR_WOULD_BLOCK};
  }
  return {libchiaking::media::AudioVerdict::accepted, 0};
}

void AndroidMediaSink::on_feedback(
    const libchiaking::controllers::ControllerFeedback& feedback) {
  (void)feedback;
}

auto AndroidMediaSink::decoder_name() const -> std::string_view {
  return "Android MediaCodec";
}

}  // namespace nyxian::android
