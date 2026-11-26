#pragma once

#import <Foundation/Foundation.h>

#include "../include/libchiaking/platform/http/provider.hpp"

namespace nyxian {

class ChiakiHTTPProvider final
    : public libchiaking::platform::HttpProvider {
public:
    ChiakiHTTPProvider() = default;
    ~ChiakiHTTPProvider() override = default;

    auto perform(
        const libchiaking::platform::HttpRequest& request,
        const libchiaking::platform::StopToken& stop_token
    ) -> libchiaking::Expected<
        libchiaking::platform::HttpResponse,
        libchiaking::platform::HttpError
    > override;
};

}
