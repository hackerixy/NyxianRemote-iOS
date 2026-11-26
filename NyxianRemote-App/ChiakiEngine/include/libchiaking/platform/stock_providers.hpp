/// @file
/// @brief Umbrella header for the stock providers a frontend composes a
/// platform from: DefaultPlatform, the OpenSSL, BoringSSL and libnx crypto
/// providers, the libcurl HTTP and WebSocket providers, the OpenSSL DTLS
/// provider and Horizon threading, with the provider interfaces from
/// platform.hpp.
#pragma once

#include "crypto/boringssl/provider.hpp"
#include "crypto/libnx/provider.hpp"
#include "crypto/openssl/provider.hpp"
#include "curl/services.hpp"
#include "default.hpp"
#include "defaults.hpp"
#include "dtls/openssl/provider.hpp"
#include "http/curl/multi_provider.hpp"
#include "http/curl/provider.hpp"
#include "http/curl/selected_provider.hpp"
#include "platform.hpp"
#include "runtime/horizon_threading.hpp"
#include "websocket/curl/provider.hpp"
