/// @file
/// @brief Includes everything needed to start and run play sessions: Play,
/// Session and InternetPairer.
#pragma once

namespace libchiaking::play {

/// @brief Starts play sessions and tracks the live one. Get it from
/// ChiakiNg::play.
class Play;
/// @brief One play session, from the first connection attempt until it has
/// ended.
class Session;
/// @brief Pairs with a console over the internet with the player's PSN account.
class InternetPairer;

}  // namespace libchiaking::play

#include "catalog.hpp"
#include "consoles.hpp"
#include "detail/play/internet_pairer.hpp"
#include "detail/play/play.hpp"
#include "detail/play/session.hpp"
#include "play_types.hpp"
