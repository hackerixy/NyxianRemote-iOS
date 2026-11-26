/// @file
/// @brief Umbrella header for every platform port a host can provide: crypto,
/// networking, the clock, random and threading ports, diagnostics, storage,
/// HTTP and WebSocket. The stock implementations are in
/// libchiaking/platform/defaults.hpp and libchiaking/platform/stock_providers.hpp,
/// and the conformance suites in libchiaking/testing/platform_conformance.hpp.
#pragma once

#include "../detail/expected.hpp"
#include "crypto/error.hpp"
#include "crypto/provider.hpp"
#include "diagnostics/provider.hpp"
#include "error.hpp"
#include "factory.hpp"
#include "http/provider.hpp"
#include "net/dns.hpp"
#include "net/error.hpp"
#include "net/interfaces.hpp"
#include "net/poller.hpp"
#include "net/provider.hpp"
#include "net/socket.hpp"
#include "net/types.hpp"
#include "runtime/clock_provider.hpp"
#include "runtime/random_provider.hpp"
#include "runtime/threading.hpp"
#include "storage/record_store.hpp"
#include "websocket/provider.hpp"
