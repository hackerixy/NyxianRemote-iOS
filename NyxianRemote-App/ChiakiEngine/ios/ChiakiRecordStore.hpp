#pragma once

#include "../include/libchiaking/platform/storage/record_store.hpp"

#include <filesystem>
#include <mutex>

namespace nyxian {

class ChiakiRecordStore final
    : public libchiaking::platform::RecordStore {
public:
    explicit ChiakiRecordStore(std::filesystem::path root);

    auto read(const libchiaking::platform::RecordName& name)
        -> libchiaking::Expected<
            libchiaking::platform::StoredRecord,
            libchiaking::platform::StorageError> override;

    auto write_atomic(
        const libchiaking::platform::RecordName& name,
        std::span<const std::byte> data)
        -> libchiaking::Expected<void,
            libchiaking::platform::StorageError> override;

    auto erase(const libchiaking::platform::RecordName& name)
        -> libchiaking::Expected<void,
            libchiaking::platform::StorageError> override;

    auto erase_prefix(const libchiaking::platform::RecordName& prefix)
        -> libchiaking::Expected<void,
            libchiaking::platform::StorageError> override;

    auto list(const libchiaking::platform::RecordName& prefix)
        -> libchiaking::Expected<
            std::vector<libchiaking::platform::RecordListing>,
            libchiaking::platform::StorageError> override;

    auto erase_legacy_file(std::string_view file_name)
        -> libchiaking::Expected<void,
            libchiaking::platform::StorageError> override;

private:
    auto path_for(
        const libchiaking::platform::RecordName& name) const
        -> std::filesystem::path;

    std::filesystem::path root_;
    std::mutex mutex_;
};

}
