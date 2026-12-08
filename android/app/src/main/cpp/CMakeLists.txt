cmake_minimum_required(VERSION 3.22.1)
project(nyxian_android LANGUAGES C CXX)

# Chiaki-ng uses C++20. Build its real protocol/session core for Android;
# Android-specific providers and the MediaCodec frontend are wired separately.
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)

set(LIBCHIAKING_BUILD_TESTS OFF CACHE BOOL "" FORCE)
set(LIBCHIAKING_KAKUSAN OFF CACHE BOOL "" FORCE)
set(LIBCHIAKING_CLOUD OFF CACHE BOOL "" FORCE)
set(LIBCHIAKING_CRYPTO_OPENSSL OFF CACHE BOOL "" FORCE)
set(LIBCHIAKING_CRYPTO_BORINGSSL OFF CACHE BOOL "" FORCE)
set(LIBCHIAKING_CURL OFF CACHE BOOL "" FORCE)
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
        target_compile_options(${chiaki_target} PRIVATE -Wno-error=missing-field-initializers)
    endif()
endforeach()

# Android hardware video decoder used by the Remote Play media frontend.
add_library(nyxian_decoder SHARED\n    android_decoder.cpp\n    android_media_sink.cpp)
target_compile_features(nyxian_decoder PRIVATE cxx_std_20)
target_link_libraries(nyxian_decoder PRIVATE\n    mediandk aaudio android log\n    libchiaking libchiaking_media_opus)
