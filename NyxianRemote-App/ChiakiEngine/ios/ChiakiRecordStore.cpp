#include "ChiakiRecordStore.hpp"

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <fstream>
#include <string>
#include <system_error>

#include <fcntl.h>
#include <unistd.h>

namespace nyxian {

using namespace libchiaking;
using namespace libchiaking::platform;
namespace fs = std::filesystem;

ChiakiRecordStore::ChiakiRecordStore(fs::path root)
    : root_(std::move(root)) {
    std::error_code ec;
    fs::create_directories(root_, ec);
}

auto ChiakiRecordStore::path_for(const RecordName& name) const
    -> fs::path {
    fs::path result = root_;
    std::string_view text = name.text();
    std::size_t start = 0;

    while (start < text.size()) {
        const auto end = text.find('/', start);
        const auto segment = text.substr(
            start,
            end == std::string_view::npos
                ? text.size() - start
                : end - start);

        result /= std::string(segment);

        if (end == std::string_view::npos)
            break;

        start = end + 1;
    }

    return result / "_record";
}

auto ChiakiRecordStore::read(const RecordName& name)
    -> Expected<StoredRecord, StorageError> {
    std::lock_guard lock(mutex_);

    const auto path = path_for(name);
    std::error_code ec;

    if (!fs::exists(path, ec))
        return unexpected(ec ? StorageError::read_failed
                             : StorageError::not_found);

    std::ifstream file(path, std::ios::binary | std::ios::ate);
    if (!file)
        return unexpected(StorageError::read_failed);

    const auto size = file.tellg();
    if (size < 0)
        return unexpected(StorageError::read_failed);

    StoredRecord record;
    record.data.resize(static_cast<std::size_t>(size));

    file.seekg(0);
    if (!record.data.empty()) {
        file.read(
            reinterpret_cast<char*>(record.data.data()),
            static_cast<std::streamsize>(record.data.size()));

        if (!file)
            return unexpected(StorageError::read_failed);
    }

    const auto modified = fs::last_write_time(path, ec);
    if (!ec) {
        record.modified_at =
            std::chrono::time_point_cast<
                std::chrono::system_clock::duration>(
                modified - fs::file_time_type::clock::now()
                + std::chrono::system_clock::now());
    }

    return record;
}

auto ChiakiRecordStore::write_atomic(
    const RecordName& name,
    std::span<const std::byte> data)
    -> Expected<void, StorageError> {
    std::lock_guard lock(mutex_);

    const auto destination = path_for(name);
    std::error_code ec;

    fs::create_directories(destination.parent_path(), ec);
    if (ec)
        return unexpected(StorageError::write_failed);

    const auto temporary = destination.string()
        + ".tmp."
        + std::to_string(static_cast<long long>(getpid()))
        + "."
        + std::to_string(
            std::chrono::steady_clock::now()
                .time_since_epoch().count());

    const int fd = ::open(
        temporary.c_str(),
        O_WRONLY | O_CREAT | O_EXCL,
        0600);

    if (fd < 0)
        return unexpected(StorageError::write_failed);

    bool success = true;
    std::size_t offset = 0;

    while (offset < data.size()) {
        const auto written = ::write(
            fd,
            data.data() + offset,
            data.size() - offset);

        if (written < 0) {
            if (errno == EINTR)
                continue;
            success = false;
            break;
        }

        if (written == 0) {
            success = false;
            break;
        }

        offset += static_cast<std::size_t>(written);
    }

    if (success && ::fsync(fd) != 0)
        success = false;

    if (::close(fd) != 0)
        success = false;

    if (success &&
        ::rename(temporary.c_str(), destination.c_str()) != 0)
        success = false;

    if (!success) {
        ::unlink(temporary.c_str());
        return unexpected(StorageError::write_failed);
    }

    const int directoryFD = ::open(
        destination.parent_path().c_str(),
        O_RDONLY);

    if (directoryFD >= 0) {
        ::fsync(directoryFD);
        ::close(directoryFD);
    }

    return {};
}

auto ChiakiRecordStore::erase(const RecordName& name)
    -> Expected<void, StorageError> {
    std::lock_guard lock(mutex_);

    std::error_code ec;
    const auto directory = path_for(name).parent_path();

    if (!fs::exists(directory, ec))
        return unexpected(ec ? StorageError::remove_failed
                             : StorageError::not_found);

    fs::remove_all(directory, ec);

    if (ec)
        return unexpected(StorageError::remove_failed);

    return {};
}

auto ChiakiRecordStore::erase_prefix(const RecordName& prefix)
    -> Expected<void, StorageError> {
    std::lock_guard lock(mutex_);

    std::error_code ec;
    const auto directory = path_for(prefix).parent_path();

    if (!fs::exists(directory, ec))
        return ec ? Expected<void, StorageError>(
                        unexpected(StorageError::remove_failed))
                  : Expected<void, StorageError>();

    fs::remove_all(directory, ec);

    if (ec)
        return unexpected(StorageError::remove_failed);

    return {};
}

auto ChiakiRecordStore::list(const RecordName& prefix)
    -> Expected<std::vector<RecordListing>, StorageError> {
    std::lock_guard lock(mutex_);

    std::vector<RecordListing> result;
    const auto directory = path_for(prefix).parent_path();

    std::error_code ec;

    if (!fs::exists(directory, ec)) {
        if (ec)
            return unexpected(StorageError::read_failed);
        return result;
    }

    auto addRecord = [&](const fs::path& path) {
        if (path.filename() != "_record")
            return;

        auto relative = fs::relative(path.parent_path(), root_, ec);
        if (ec) {
            ec.clear();
            return;
        }

        const std::string text = relative.generic_string();
        auto name = RecordName::parse(text);
        if (!name)
            return;

        const auto bytes = fs::file_size(path, ec);
        if (ec) {
            ec.clear();
            return;
        }

        const auto modified = fs::last_write_time(path, ec);
        if (ec) {
            ec.clear();
            return;
        }

        const auto systemTime =
            std::chrono::time_point_cast<
                std::chrono::system_clock::duration>(
                modified - fs::file_time_type::clock::now()
                + std::chrono::system_clock::now());

        result.push_back(RecordListing{
            std::move(*name),
            static_cast<std::uint64_t>(bytes),
            systemTime
        });
    };

    const auto ownRecord = directory / "_record";
    if (fs::is_regular_file(ownRecord, ec))
        addRecord(ownRecord);

    ec.clear();

    for (fs::recursive_directory_iterator it(directory, ec), end;
         it != end && !ec;
         it.increment(ec)) {
        if (it->path() != ownRecord && it->is_regular_file(ec))
            addRecord(it->path());
        ec.clear();
    }

    if (ec)
        return unexpected(StorageError::read_failed);

    std::sort(
        result.begin(),
        result.end(),
        [](const auto& a, const auto& b) {
            return a.name < b.name;
        });

    return result;
}

auto ChiakiRecordStore::erase_legacy_file(
    std::string_view file_name)
    -> Expected<void, StorageError> {
    if (!RecordStore::is_legacy_file_name(file_name))
        return unexpected(StorageError::invalid_argument);

    std::lock_guard lock(mutex_);

    std::error_code ec;
    fs::remove(root_ / std::string(file_name), ec);

    if (ec)
        return unexpected(StorageError::remove_failed);

    return {};
}

}
