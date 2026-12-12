cmake_minimum_required(VERSION 3.22.1)
project(nyxian_android LANGUAGES C CXX)

# Chiaki-ng uses C++20. Build its real protocol/session core for Android;
# Android-specific providers and the MediaCodec frontend are wired separately.
set(CMAKE_CXX_STANDARD 23)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

set(LIBCHIAKING_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(LIBCHIAKING_KAKUSAN ON CACHE BOOL "" FORCE)
set(LIBCHIAKING_CLOUD OFF CACHE BOOL "" FORCE)
set(LIBCHIAKING_CRYPTO_OPENSSL ON CACHE BOOL "" FORCE)
set(LIBCHIAKING_CRYPTO_BORINGSSL OFF CACHE BOOL "" FORCE)
set(LIBCHIAKING_CURL ON CACHE BOOL "" FORCE)
set(LIBCHIAKING_MEDIA_OPUS ON CACHE BOOL "" FORCE)

add_subdirectory(${CMAKE_CURRENT_LIST_DIR}/../../../../../vendor/chiaki-ng-core
                 ${CMAKE_CURRENT_BINARY_DIR}/chiaki-ng-core)

add_library(nyxian_discovery SHARED discovery.cpp)
target_compile_features(nyxian_discovery PRIVATE cxx_std_20)
target_link_libraries(nyxian_discovery PRIVATE log libchiaking_chiaki_ng)

# Android Clang diagnoses some upstream designated aggregate initializers
# more strictly; retain the warning but do not promote it to an error.
foreach(chiaki_target IN ITEMS libchiaking libchiaking_chiaki_ng)
    if(TARGET ${chiaki_target})
        target_compile_options(${chiaki_target} PRIVATE
            -Wno-error=missing-field-initializers
            -Wno-error=reorder-init-list)
    endif()
endforeach()

# Android hardware video decoder used by the Remote Play media frontend.
add_library(nyxian_decoder SHARED
    android_decoder.cpp
    android_media_sink.cpp
    android_runtime.cpp
    android_keystore_bridge.cpp)
target_compile_features(nyxian_decoder PRIVATE cxx_std_23)
target_link_libraries(nyxian_decoder PRIVATE
    mediandk aaudio android log
    libchiaking_chiaki_ng libchiaking libchiaking_media_opus
    libchiaking_crypto_openssl libchiaking_curl
    libchiaking_default_platform)
