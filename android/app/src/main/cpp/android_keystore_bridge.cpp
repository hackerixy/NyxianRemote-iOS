#include "android_keystore_bridge.hpp"
#include <limits>
#include <mutex>
#include <string>
namespace nyxian::android::keystore {
namespace {
JavaVM* g_vm = nullptr;
jobject g_context = nullptr;
jclass g_store_class = nullptr;
jmethodID g_put = nullptr, g_get = nullptr, g_contains = nullptr, g_delete = nullptr;
std::mutex g_mutex;
class ScopedEnv {
 public:
  ScopedEnv() {
    if (!g_vm) return;
    const jint state = g_vm->GetEnv(reinterpret_cast<void**>(&env_), JNI_VERSION_1_6);
    if (state == JNI_EDETACHED) {
      if (g_vm->AttachCurrentThread(&env_, nullptr) == JNI_OK) attached_ = true;
      else env_ = nullptr;
    } else if (state != JNI_OK) env_ = nullptr;
  }
  ~ScopedEnv() { if (attached_ && g_vm) g_vm->DetachCurrentThread(); }
  JNIEnv* get() const { return env_; }
 private:
  JNIEnv* env_ = nullptr;
  bool attached_ = false;
};
void clear_exception(JNIEnv* env) { if (env && env->ExceptionCheck()) env->ExceptionClear(); }
jstring make_name(JNIEnv* env, std::string_view name) {
  const std::string owned{name};
  return env->NewStringUTF(owned.c_str());
}
}
extern "C" JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM* vm, void*) {
  std::lock_guard lock(g_mutex);
  g_vm = vm;
  return JNI_VERSION_1_6;
}
auto initialize(JNIEnv* env, jobject context) -> bool {
  if (!env || !context) return false;
  std::lock_guard lock(g_mutex);
  jclass local = env->FindClass("com/hackerixy/nyxianremote/SecureStore");
  if (!local) { clear_exception(env); return false; }
  jclass global = static_cast<jclass>(env->NewGlobalRef(local));
  env->DeleteLocalRef(local);
  if (!global) return false;
  const auto put_id = env->GetStaticMethodID(global, "put", "(Landroid/content/Context;Ljava/lang/String;[B)Z");
  const auto get_id = env->GetStaticMethodID(global, "get", "(Landroid/content/Context;Ljava/lang/String;)[B");
  const auto contains_id = env->GetStaticMethodID(global, "contains", "(Landroid/content/Context;Ljava/lang/String;)Z");
  const auto delete_id = env->GetStaticMethodID(global, "delete", "(Landroid/content/Context;Ljava/lang/String;)Z");
  if (!put_id || !get_id || !contains_id || !delete_id || env->ExceptionCheck()) {
    clear_exception(env); env->DeleteGlobalRef(global); return false;
  }
  jclass context_class = env->GetObjectClass(context);
  if (!context_class) { env->DeleteGlobalRef(global); return false; }
  jmethodID app_method = env->GetMethodID(context_class, "getApplicationContext", "()Landroid/content/Context;");
  env->DeleteLocalRef(context_class);
  if (!app_method) { clear_exception(env); env->DeleteGlobalRef(global); return false; }
  jobject app = env->CallObjectMethod(context, app_method);
  if (env->ExceptionCheck() || !app) {
    clear_exception(env); env->DeleteGlobalRef(global); return false;
  }
  jobject app_global = env->NewGlobalRef(app);
  env->DeleteLocalRef(app);
  if (!app_global) { env->DeleteGlobalRef(global); return false; }
  if (g_context) env->DeleteGlobalRef(g_context);
  if (g_store_class) env->DeleteGlobalRef(g_store_class);
  g_context = app_global; g_store_class = global;
  g_put = put_id; g_get = get_id; g_contains = contains_id; g_delete = delete_id;
  return true;
}
auto put(std::string_view name, std::span<const std::byte> value) -> bool {
  ScopedEnv scope; JNIEnv* env = scope.get(); if (!env) return false;
  std::lock_guard lock(g_mutex);
  if (!g_context || !g_store_class || value.size() > static_cast<size_t>(std::numeric_limits<jsize>::max())) return false;
  jstring key = make_name(env, name);
  jbyteArray bytes = env->NewByteArray(static_cast<jsize>(value.size()));
  if (!key || !bytes) { clear_exception(env); if (key) env->DeleteLocalRef(key); return false; }
  if (!value.empty()) env->SetByteArrayRegion(bytes, 0, static_cast<jsize>(value.size()), reinterpret_cast<const jbyte*>(value.data()));
  jboolean ok = env->CallStaticBooleanMethod(g_store_class, g_put, g_context, key, bytes);
  bool failed = env->ExceptionCheck(); clear_exception(env);
  env->DeleteLocalRef(key); env->DeleteLocalRef(bytes);
  return !failed && ok == JNI_TRUE;
}
auto get(std::string_view name, std::vector<std::byte>& value, bool& found) -> bool {
  found = false; value.clear();
  ScopedEnv scope; JNIEnv* env = scope.get(); if (!env) return false;
  std::lock_guard lock(g_mutex);
  if (!g_context || !g_store_class) return false;
  jstring key = make_name(env, name); if (!key) { clear_exception(env); return false; }
  auto bytes = static_cast<jbyteArray>(env->CallStaticObjectMethod(g_store_class, g_get, g_context, key));
  if (env->ExceptionCheck()) { clear_exception(env); env->DeleteLocalRef(key); return false; }
  jboolean exists = env->CallStaticBooleanMethod(g_store_class, g_contains, g_context, key);
  if (env->ExceptionCheck()) { clear_exception(env); if (bytes) env->DeleteLocalRef(bytes); env->DeleteLocalRef(key); return false; }
  found = exists == JNI_TRUE;
  if (found && !bytes) { env->DeleteLocalRef(key); return false; }
  if (bytes) {
    const jsize n = env->GetArrayLength(bytes);
    value.resize(static_cast<size_t>(n));
    if (n) env->GetByteArrayRegion(bytes, 0, n, reinterpret_cast<jbyte*>(value.data()));
  }
  bool failed = env->ExceptionCheck(); clear_exception(env);
  if (bytes) env->DeleteLocalRef(bytes);
  env->DeleteLocalRef(key);
  if (failed) { value.clear(); return false; }
  return true;
}
auto erase(std::string_view name) -> bool {
  ScopedEnv scope; JNIEnv* env = scope.get(); if (!env) return false;
  std::lock_guard lock(g_mutex);
  if (!g_context || !g_store_class) return false;
  jstring key = make_name(env, name); if (!key) { clear_exception(env); return false; }
  jboolean ok = env->CallStaticBooleanMethod(g_store_class, g_delete, g_context, key);
  bool failed = env->ExceptionCheck(); clear_exception(env);
  env->DeleteLocalRef(key);
  return !failed && ok == JNI_TRUE;
}
}
