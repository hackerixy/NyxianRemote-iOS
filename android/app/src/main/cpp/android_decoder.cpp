#include <jni.h>
#include <android/native_window_jni.h>
#include <media/NdkMediaCodec.h>
#include <media/NdkMediaFormat.h>
#include <android/log.h>
#include <mutex>
#include <cstdint>

#define LOG_TAG "NyxianDecoder"
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)

namespace {
std::mutex g_mutex;
ANativeWindow* g_window = nullptr;
AMediaCodec* g_codec = nullptr;
int64_t g_pts_us = 0;

void stop_locked() {
    if (g_codec) {
        AMediaCodec_stop(g_codec);
        AMediaCodec_delete(g_codec);
        g_codec = nullptr;
    }
    g_pts_us = 0;
}
}

extern "C" JNIEXPORT void JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeSetSurface(
        JNIEnv* env, jobject, jobject surface) {
    std::lock_guard<std::mutex> lock(g_mutex);
    stop_locked();
    if (g_window) {
        ANativeWindow_release(g_window);
        g_window = nullptr;
    }
    if (surface) g_window = ANativeWindow_fromSurface(env, surface);
}

extern "C" JNIEXPORT jint JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeConfigureDecoder(
        JNIEnv* env, jobject, jstring mime, jint width, jint height) {
    if (!mime || width <= 0 || height <= 0) return AMEDIA_ERROR_INVALID_PARAMETER;
    const char* mime_chars = env->GetStringUTFChars(mime, nullptr);
    if (!mime_chars) return AMEDIA_ERROR_INVALID_PARAMETER;

    std::lock_guard<std::mutex> lock(g_mutex);
    stop_locked();
    if (!g_window) {
        env->ReleaseStringUTFChars(mime, mime_chars);
        return AMEDIA_ERROR_INVALID_OBJECT;
    }

    g_codec = AMediaCodec_createDecoderByType(mime_chars);
    env->ReleaseStringUTFChars(mime, mime_chars);
    if (!g_codec) return AMEDIA_ERROR_UNSUPPORTED;

    AMediaFormat* format = AMediaFormat_new();
    AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_WIDTH, width);
    AMediaFormat_setInt32(format, AMEDIAFORMAT_KEY_HEIGHT, height);
    media_status_t status = AMediaCodec_configure(g_codec, format, g_window, nullptr, 0);
    AMediaFormat_delete(format);
    if (status == AMEDIA_OK) status = AMediaCodec_start(g_codec);
    if (status != AMEDIA_OK) {
        LOGE("MediaCodec configure/start failed: %d", status);
        stop_locked();
        return status;
    }
    return AMEDIA_OK;
}

extern "C" JNIEXPORT jint JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeQueueVideoFrame(
        JNIEnv* env, jobject, jbyteArray frame, jboolean render) {
    if (!frame) return AMEDIA_ERROR_INVALID_PARAMETER;
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_codec) return AMEDIA_ERROR_INVALID_OBJECT;

    const jsize length = env->GetArrayLength(frame);
    if (length <= 0) return AMEDIA_ERROR_INVALID_PARAMETER;
    ssize_t input_index = AMediaCodec_dequeueInputBuffer(g_codec, 0);
    if (input_index < 0) return AMEDIACODEC_INFO_TRY_AGAIN_LATER;

    size_t capacity = 0;
    uint8_t* input = AMediaCodec_getInputBuffer(g_codec, input_index, &capacity);
    if (!input || static_cast<size_t>(length) > capacity) {
        AMediaCodec_queueInputBuffer(g_codec, input_index, 0, 0, g_pts_us, 0);
        return AMEDIA_ERROR_MALFORMED;
    }
    env->GetByteArrayRegion(frame, 0, length, reinterpret_cast<jbyte*>(input));
    if (env->ExceptionCheck()) {
        env->ExceptionClear();
        AMediaCodec_queueInputBuffer(g_codec, input_index, 0, 0, g_pts_us, 0);
        return AMEDIA_ERROR_UNKNOWN;
    }

    const int64_t pts = g_pts_us;
    g_pts_us += 16667;
    media_status_t status = AMediaCodec_queueInputBuffer(
            g_codec, input_index, 0, static_cast<size_t>(length), pts, 0);
    if (status != AMEDIA_OK) return status;

    AMediaCodecBufferInfo info{};
    ssize_t output_index;
    while ((output_index = AMediaCodec_dequeueOutputBuffer(g_codec, &info, 0)) >= 0) {
        AMediaCodec_releaseOutputBuffer(g_codec, output_index, render == JNI_TRUE);
    }
    return AMEDIA_OK;
}

extern "C" JNIEXPORT void JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeStopDecoder(JNIEnv*, jobject) {
    std::lock_guard<std::mutex> lock(g_mutex);
    stop_locked();
}

extern "C" JNIEXPORT void JNICALL
Java_com_hackerixy_nyxianremote_MainActivity_nativeReleaseSurface(JNIEnv*, jobject) {
    std::lock_guard<std::mutex> lock(g_mutex);
    stop_locked();
    if (g_window) {
        ANativeWindow_release(g_window);
        g_window = nullptr;
    }
}
