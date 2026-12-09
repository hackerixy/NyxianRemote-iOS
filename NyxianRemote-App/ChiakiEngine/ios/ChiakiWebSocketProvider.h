#pragma once

#import <Foundation/Foundation.h>
#include "../include/libchiaking/platform/websocket/provider.hpp"

namespace nyxian {
class ChiakiWebSocketProvider final : public libchiaking::platform::WebSocketProvider {
public:
    auto connect(
        const libchiaking::platform::WebSocketRequest& request,
        const libchiaking::platform::StopToken& stop_token
    ) -> libchiaking::Expected<
        std::unique_ptr<libchiaking::platform::WebSocketConnection>,
        libchiaking::platform::WebSocketError
    > override;
};
}
