#pragma once
#include <array>
#include <cstddef>

namespace nyxian {
class ChiakiKeychain final {
public:
    static constexpr std::size_t KeySize = 64;
    using Key = std::array<std::byte, KeySize>;

    static bool loadOrCreateKey(Key& key);
    static bool deleteKey();
};
}
