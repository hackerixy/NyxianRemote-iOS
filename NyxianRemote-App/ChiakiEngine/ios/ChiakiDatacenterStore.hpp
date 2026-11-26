#pragma once

#include "ChiakiRecordStore.hpp"

#include "../include/libchiaking/detail/play/datacenter.hpp"

#include <mutex>
#include <optional>
#include <span>
#include <vector>

namespace nyxian {

class ChiakiDatacenterStore final
    : public libchiaking::play::DatacenterStore {
public:
    explicit ChiakiDatacenterStore(ChiakiRecordStore& records);

    auto load(libchiaking::catalog::ServiceGeneration service)
        -> libchiaking::Expected<
            std::vector<libchiaking::play::DatacenterMeasurement>,
            libchiaking::play::DatacenterStore::Error> override;

    auto save(
        libchiaking::catalog::ServiceGeneration service,
        std::span<const libchiaking::play::DatacenterMeasurement>
            measurements)
        -> libchiaking::Expected<
            void,
            libchiaking::play::DatacenterStore::Error> override;

private:
    auto record_name(libchiaking::catalog::ServiceGeneration service)
        -> std::optional<libchiaking::platform::RecordName>;

    ChiakiRecordStore& records_;
    std::mutex mutex_;
};

}
