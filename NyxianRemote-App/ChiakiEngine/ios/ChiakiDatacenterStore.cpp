#include "ChiakiDatacenterStore.hpp"
#include <algorithm>

#include <array>
#include <cstddef>
#include <cstdint>
#include <limits>
#include <string>
#include <string_view>

namespace nyxian {

using namespace libchiaking;

namespace {

constexpr std::array<std::byte, 4> magic{
    std::byte{'N'}, std::byte{'Y'},
    std::byte{'X'}, std::byte{'D'}
};

constexpr std::uint32_t format_version = 1;
constexpr std::uint32_t maximum_measurements = 64;
constexpr std::uint32_t maximum_samples = 256;
constexpr std::uint32_t maximum_name_bytes = 256;
constexpr std::uint32_t maximum_address_bytes = 1024;

class Writer {
public:
    void u32(std::uint32_t value) {
        for (unsigned i = 0; i < 4; ++i)
            data.push_back(
                static_cast<std::byte>((value >> (i * 8)) & 0xff));
    }

    void i32(std::int32_t value) {
        u32(static_cast<std::uint32_t>(value));
    }

    void i64(std::int64_t value) {
        const auto bits = static_cast<std::uint64_t>(value);
        for (unsigned i = 0; i < 8; ++i)
            data.push_back(
                static_cast<std::byte>((bits >> (i * 8)) & 0xff));
    }

    void string(std::string_view value) {
        u32(static_cast<std::uint32_t>(value.size()));
        for (unsigned char c : value)
            data.push_back(static_cast<std::byte>(c));
    }

    std::vector<std::byte> data;
};

class Reader {
public:
    explicit Reader(std::span<const std::byte> input)
        : input_(input) {}

    bool bytes(std::span<std::byte> output) {
        if (output.size() > input_.size() - position_)
            return false;

        std::copy_n(
            input_.begin() + static_cast<std::ptrdiff_t>(position_),
            output.size(),
            output.begin());

        position_ += output.size();
        return true;
    }

    bool u32(std::uint32_t& value) {
        if (remaining() < 4)
            return false;

        value = 0;
        for (unsigned i = 0; i < 4; ++i) {
            value |= static_cast<std::uint32_t>(
                std::to_integer<unsigned char>(
                    input_[position_++])) << (i * 8);
        }
        return true;
    }

    bool i32(std::int32_t& value) {
        std::uint32_t raw;
        if (!u32(raw))
            return false;
        value = static_cast<std::int32_t>(raw);
        return true;
    }

    bool i64(std::int64_t& value) {
        if (remaining() < 8)
            return false;

        std::uint64_t raw = 0;
        for (unsigned i = 0; i < 8; ++i) {
            raw |= static_cast<std::uint64_t>(
                std::to_integer<unsigned char>(
                    input_[position_++])) << (i * 8);
        }
        value = static_cast<std::int64_t>(raw);
        return true;
    }

    bool string(std::string& value, std::uint32_t maximum) {
        std::uint32_t size;
        if (!u32(size) || size > maximum || remaining() < size)
            return false;

        value.resize(size);
        for (std::uint32_t i = 0; i < size; ++i) {
            value[i] = static_cast<char>(
                std::to_integer<unsigned char>(
                    input_[position_++]));
        }
        return true;
    }

    std::size_t remaining() const {
        return input_.size() - position_;
    }

private:
    std::span<const std::byte> input_;
    std::size_t position_{0};
};

auto encode(
    std::span<const play::DatacenterMeasurement> measurements)
    -> std::optional<std::vector<std::byte>> {
    if (measurements.size() > maximum_measurements)
        return std::nullopt;

    Writer writer;
    writer.data.insert(writer.data.end(), magic.begin(), magic.end());
    writer.u32(format_version);
    writer.u32(static_cast<std::uint32_t>(measurements.size()));

    for (const auto& measurement : measurements) {
        const auto name = measurement.name().text();
        const auto& probe = measurement.probe();

        if (name.empty() || name.size() > maximum_name_bytes ||
            probe.samples.size() > maximum_samples ||
            probe.public_address.size() > maximum_address_bytes)
            return std::nullopt;

        writer.string(name);
        writer.i64(measurement.round_trip().count());
        writer.i64(
            measurement.measured_at().time_since_epoch().count());

        writer.u32(static_cast<std::uint32_t>(probe.samples.size()));
        for (const auto& sample : probe.samples)
            writer.i64(sample.count());

        writer.i32(probe.mtu_in);
        writer.i32(probe.mtu_out);
        writer.i32(probe.port);
        writer.string(probe.public_address);
        writer.i32(probe.max_bandwidth);
        writer.i32(probe.bandwidth_kbps);
        writer.i64(probe.bandwidth_measured_at.time_since_epoch().count());
        writer.i64(probe.bandwidth_round_trip.count());
    }

    return std::move(writer.data);
}

auto decode(std::span<const std::byte> data)
    -> std::optional<std::vector<play::DatacenterMeasurement>> {
    if (data.size() < magic.size() + 8)
        return std::nullopt;

    Reader reader(data);

    std::array<std::byte, 4> found_magic{};
    if (!reader.bytes(found_magic) || found_magic != magic)
        return std::nullopt;

    std::uint32_t version;
    std::uint32_t count;

    if (!reader.u32(version) || version != format_version ||
        !reader.u32(count) || count > maximum_measurements)
        return std::nullopt;

    std::vector<play::DatacenterMeasurement> result;
    result.reserve(count);

    for (std::uint32_t index = 0; index < count; ++index) {
        std::string name_text;
        std::int64_t round_trip;
        std::int64_t measured_at;

        if (!reader.string(name_text, maximum_name_bytes) ||
            !reader.i64(round_trip) ||
            !reader.i64(measured_at))
            return std::nullopt;

        auto name = play::DatacenterName::parse(name_text);
        if (!name)
            return std::nullopt;

        std::uint32_t sample_count;
        if (!reader.u32(sample_count) ||
            sample_count > maximum_samples)
            return std::nullopt;

        play::DatacenterMeasurement::Probe probe;
        probe.samples.reserve(sample_count);

        for (std::uint32_t i = 0; i < sample_count; ++i) {
            std::int64_t sample;
            if (!reader.i64(sample))
                return std::nullopt;
            probe.samples.emplace_back(
                std::chrono::milliseconds(sample));
        }

        if (!reader.i32(probe.mtu_in) ||
            !reader.i32(probe.mtu_out) ||
            !reader.i32(probe.port) ||
            !reader.string(probe.public_address,
                           maximum_address_bytes) ||
            !reader.i32(probe.max_bandwidth) ||
            !reader.i32(probe.bandwidth_kbps))
            return std::nullopt;

        std::int64_t bandwidth_time;
        std::int64_t bandwidth_rtt;

        if (!reader.i64(bandwidth_time) ||
            !reader.i64(bandwidth_rtt))
            return std::nullopt;

        probe.bandwidth_measured_at =
            play::DatacenterMeasurement::Time{
                std::chrono::milliseconds(bandwidth_time)};

        probe.bandwidth_round_trip =
            std::chrono::milliseconds(bandwidth_rtt);

        auto measurement = play::DatacenterMeasurement::create(
            std::move(*name),
            std::chrono::milliseconds(round_trip),
            play::DatacenterMeasurement::Time{
                std::chrono::milliseconds(measured_at)},
            std::move(probe));

        if (!measurement)
            return std::nullopt;

        result.push_back(std::move(*measurement));
    }

    if (reader.remaining() != 0)
        return std::nullopt;

    return result;
}

}

ChiakiDatacenterStore::ChiakiDatacenterStore(
    ChiakiRecordStore& records)
    : records_(records) {}

auto ChiakiDatacenterStore::record_name(
    catalog::ServiceGeneration service)
    -> std::optional<platform::RecordName> {
    switch (service) {
        case catalog::ServiceGeneration::old_service:
            return platform::RecordName::parse(
                "datacenters/old-service");

        case catalog::ServiceGeneration::ps5_cloud:
            return platform::RecordName::parse(
                "datacenters/ps5-cloud");
    }

    return std::nullopt;
}

auto ChiakiDatacenterStore::load(
    catalog::ServiceGeneration service)
    -> Expected<std::vector<play::DatacenterMeasurement>,
                play::DatacenterStore::Error> {
    std::lock_guard lock(mutex_);

    const auto name = record_name(service);
    if (!name)
        return unexpected(play::DatacenterStore::Error::unavailable);

    auto stored = records_.read(*name);

    if (!stored) {
        if (stored.error() == platform::StorageError::not_found)
            return std::vector<play::DatacenterMeasurement>{};

        return unexpected(play::DatacenterStore::Error::unavailable);
    }

    auto decoded = decode(stored->data);
    if (!decoded)
        return unexpected(play::DatacenterStore::Error::unavailable);

    return std::move(*decoded);
}

auto ChiakiDatacenterStore::save(
    catalog::ServiceGeneration service,
    std::span<const play::DatacenterMeasurement> measurements)
    -> Expected<void, play::DatacenterStore::Error> {
    std::lock_guard lock(mutex_);

    const auto name = record_name(service);
    if (!name)
        return unexpected(play::DatacenterStore::Error::unavailable);

    if (measurements.empty()) {
        auto erased = records_.erase(*name);

        if (!erased &&
            erased.error() != platform::StorageError::not_found)
            return unexpected(play::DatacenterStore::Error::unavailable);

        return {};
    }

    auto encoded = encode(measurements);
    if (!encoded)
        return unexpected(play::DatacenterStore::Error::unavailable);

    auto written = records_.write_atomic(*name, *encoded);
    if (!written)
        return unexpected(play::DatacenterStore::Error::unavailable);

    return {};
}

}
