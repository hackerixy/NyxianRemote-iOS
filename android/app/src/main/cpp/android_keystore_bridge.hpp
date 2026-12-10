#pragma once
#include <jni.h>
#include <cstddef>
#include <span>
#include <string_view>
#include <vector>
namespace nyxian::android::keystore {
auto initialize(JNIEnv* env, jobject context) -> bool;
auto put(std::string_view name, std::span<const std::byte> value) -> bool;
auto get(std::string_view name, std::vector<std::byte>& value, bool& found) -> bool;
auto erase(std::string_view name) -> bool;
}
