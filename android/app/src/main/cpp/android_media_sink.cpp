#include "android_media_sink.hpp"

#include <android/log.h>
#include <media/NdkMediaFormat.h>

#include <algorithm>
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

AndroidMediaSink::AndroidMediaSink(ANativeWindow* window) : window_(window) {
  if (window_) ANativeWindow_acquire(window_);
}

AndroidMediaSink::~AndroidMediaSink() {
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

auto AndroidMediaSink::on_audio(const libchiaking::media::AudioUnit& unit)
    -> libchiaking::media::AudioResult {
  (void)unit;
  // Audio is deliberately reported as unavailable until the Android Opus
  // decoder and AudioTrack output are attached; never silently claim playback.
  return {libchiaking::media::AudioVerdict::failed,
          AMEDIA_ERROR_UNSUPPORTED};
}

void AndroidMediaSink::on_feedback(
    const libchiaking::controllers::ControllerFeedback& feedback) {
  (void)feedback;
}

auto AndroidMediaSink::decoder_name() const -> std::string_view {
  return "Android MediaCodec";
}

}  // namespace nyxian::android
