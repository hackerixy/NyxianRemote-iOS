#include "ChiakiCredentialStore.hpp"
#include "ChiakiKeychain.hpp"

#include <CommonCrypto/CommonCryptor.h>
#include <CommonCrypto/CommonHMAC.h>
#include <Security/Security.h>

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstring>
#include <limits>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace nyxian {
namespace {

using namespace libchiaking;
using namespace libchiaking::users;
using namespace libchiaking::platform;

constexpr std::string_view HomeRecord = "credentials/home_users";
constexpr std::string_view SignInRecord = "credentials/signed_in_users";

constexpr size_t KeyPart = 32;
constexpr size_t IVSize = kCCBlockSizeAES128;
constexpr size_t MACSize = CC_SHA256_DIGEST_LENGTH;
constexpr uint32_t MaxUsers = 256;

using Time = SavedSignIn::Time;

void wipe(void* ptr, size_t size) {
    volatile unsigned char* p =
        static_cast<volatile unsigned char*>(ptr);
    while (size--) *p++ = 0;
}

void wipe(std::vector<std::byte>& data) {
    if (!data.empty()) wipe(data.data(), data.size());
    data.clear();
}

void wipe(std::string& data) {
    if (!data.empty()) wipe(data.data(), data.size());
    data.clear();
}

struct Writer {
    std::vector<std::byte> b;

    void u8(uint8_t v) {
        b.push_back(static_cast<std::byte>(v));
    }

    void u32(uint32_t v) {
        for (int i = 0; i < 4; ++i)
            u8(static_cast<uint8_t>(v >> (i * 8)));
    }

    void u64(uint64_t v) {
        for (int i = 0; i < 8; ++i)
            u8(static_cast<uint8_t>(v >> (i * 8)));
    }

    void i64(int64_t v) {
        u64(static_cast<uint64_t>(v));
    }

    bool str(std::string_view s, size_t max = 8192) {
        if (s.size() > max ||
            s.size() > std::numeric_limits<uint32_t>::max())
            return false;

        u32(static_cast<uint32_t>(s.size()));
        for (unsigned char c : s) u8(c);
        return true;
    }

    void optionalString(const std::optional<std::string>& s,
                        size_t max = 1024) {
        u8(s.has_value() ? 1 : 0);
        if (s) str(*s, max);
    }

    void optionalBool(const std::optional<bool>& v) {
        u8(v.has_value() ? 1 : 0);
        if (v) u8(*v ? 1 : 0);
    }

    void optionalTime(const std::optional<Time>& t) {
        u8(t.has_value() ? 1 : 0);
        if (t) {
            const auto ms =
                std::chrono::duration_cast<std::chrono::milliseconds>(
                    t->time_since_epoch()).count();
            i64(ms);
        }
    }

    void time(Time t) {
        const auto ms =
            std::chrono::duration_cast<std::chrono::milliseconds>(
                t.time_since_epoch()).count();
        i64(ms);
    }
};

struct Reader {
    std::span<const std::byte> b;
    size_t p = 0;

    bool u8(uint8_t& v) {
        if (p >= b.size()) return false;
        v = std::to_integer<uint8_t>(b[p++]);
        return true;
    }

    bool u32(uint32_t& v) {
        v = 0;
        for (int i = 0; i < 4; ++i) {
            uint8_t x;
            if (!u8(x)) return false;
            v |= uint32_t(x) << (i * 8);
        }
        return true;
    }

    bool u64(uint64_t& v) {
        v = 0;
        for (int i = 0; i < 8; ++i) {
            uint8_t x;
            if (!u8(x)) return false;
            v |= uint64_t(x) << (i * 8);
        }
        return true;
    }

    bool i64(int64_t& v) {
        uint64_t raw;
        if (!u64(raw)) return false;
        v = static_cast<int64_t>(raw);
        return true;
    }

    bool str(std::string& s, size_t max = 8192) {
        uint32_t n;
        if (!u32(n) || n > max || p > b.size() ||
            n > b.size() - p)
            return false;

        s.assign(reinterpret_cast<const char*>(b.data() + p), n);
        p += n;
        return true;
    }

    bool optionalString(std::optional<std::string>& s,
                        size_t max = 1024) {
        uint8_t present;
        if (!u8(present) || present > 1) return false;
        if (!present) {
            s.reset();
            return true;
        }

        std::string value;
        if (!str(value, max)) return false;
        s = std::move(value);
        return true;
    }

    bool optionalBool(std::optional<bool>& v) {
        uint8_t present;
        if (!u8(present) || present > 1) return false;
        if (!present) {
            v.reset();
            return true;
        }

        uint8_t value;
        if (!u8(value) || value > 1) return false;
        v = value != 0;
        return true;
    }

    bool optionalTime(std::optional<Time>& t) {
        uint8_t present;
        if (!u8(present) || present > 1) return false;
        if (!present) {
            t.reset();
            return true;
        }

        int64_t ms;
        if (!i64(ms)) return false;
        t = Time{std::chrono::milliseconds{ms}};
        return true;
    }

    bool time(Time& t) {
        int64_t ms;
        if (!i64(ms)) return false;
        t = Time{std::chrono::milliseconds{ms}};
        return true;
    }
};

bool encrypt(std::span<const std::byte> plain,
             std::vector<std::byte>& out) {
    ChiakiKeychain::Key key{};

    if (!ChiakiKeychain::loadOrCreateKey(key))
        return false;

    std::array<std::byte, IVSize> iv{};

    if (SecRandomCopyBytes(
            kSecRandomDefault, iv.size(),
            reinterpret_cast<uint8_t*>(iv.data())) != errSecSuccess) {
        wipe(key.data(), key.size());
        return false;
    }

    std::vector<std::byte> cipher(plain.size() + IVSize);
    size_t written = 0;

    auto* keyBytes =
        reinterpret_cast<const uint8_t*>(key.data());

    const auto status = CCCrypt(
        kCCEncrypt,
        kCCAlgorithmAES,
        kCCOptionPKCS7Padding,
        keyBytes,
        KeyPart,
        iv.data(),
        plain.data(),
        plain.size(),
        cipher.data(),
        cipher.size(),
        &written);

    if (status != kCCSuccess) {
        wipe(key.data(), key.size());
        wipe(cipher);
        return false;
    }

    cipher.resize(written);

    out = {
        std::byte{0x4e}, std::byte{0x59},
        std::byte{0x58}, std::byte{0x43},
        std::byte{0x01}
    };

    out.insert(out.end(), iv.begin(), iv.end());
    out.insert(out.end(), cipher.begin(), cipher.end());

    std::array<unsigned char, MACSize> mac{};

    CCHmac(
        kCCHmacAlgSHA256,
        keyBytes + KeyPart,
        KeyPart,
        out.data(),
        out.size(),
        mac.data());

    for (auto value : mac)
        out.push_back(static_cast<std::byte>(value));

    wipe(key.data(), key.size());
    wipe(cipher);
    wipe(mac.data(), mac.size());

    return true;
}

bool decrypt(std::span<const std::byte> in,
             std::vector<std::byte>& plain) {
    if (in.size() < 5 + IVSize + 16 + MACSize ||
        in[0] != std::byte{0x4e} ||
        in[1] != std::byte{0x59} ||
        in[2] != std::byte{0x58} ||
        in[3] != std::byte{0x43} ||
        in[4] != std::byte{0x01})
        return false;

    ChiakiKeychain::Key key{};

    if (!ChiakiKeychain::loadOrCreateKey(key))
        return false;

    auto* keyBytes =
        reinterpret_cast<const uint8_t*>(key.data());

    const size_t authenticated = in.size() - MACSize;

    std::array<unsigned char, MACSize> mac{};

    CCHmac(
        kCCHmacAlgSHA256,
        keyBytes + KeyPart,
        KeyPart,
        in.data(),
        authenticated,
        mac.data());

    unsigned char difference = 0;

    for (size_t i = 0; i < MACSize; ++i) {
        difference |= mac[i] ^
            std::to_integer<unsigned char>(
                in[authenticated + i]);
    }

    wipe(mac.data(), mac.size());

    if (difference != 0) {
        wipe(key.data(), key.size());
        return false;
    }

    const size_t cipherSize = authenticated - 5 - IVSize;

    if (cipherSize == 0 || cipherSize % IVSize != 0) {
        wipe(key.data(), key.size());
        return false;
    }

    plain.resize(cipherSize + IVSize);

    size_t written = 0;

    const auto status = CCCrypt(
        kCCDecrypt,
        kCCAlgorithmAES,
        kCCOptionPKCS7Padding,
        keyBytes,
        KeyPart,
        in.data() + 5,
        in.data() + 5 + IVSize,
        cipherSize,
        plain.data(),
        plain.size(),
        &written);

    wipe(key.data(), key.size());

    if (status != kCCSuccess) {
        wipe(plain);
        return false;
    }

    plain.resize(written);
    return true;
}

auto getRecordName(std::string_view text)
    -> std::optional<RecordName> {
    return RecordName::parse(text);
}

bool writeCredential(Writer& w, std::string_view value) {
    return w.str(value, 8192);
}

bool readCredential(Reader& r, std::string& value) {
    return r.str(value, 8192);
}

bool writeSignIn(Writer& w, const SavedSignIn& user) {
    if (!w.str(user.account.decimal(), 20) ||
        !w.str(user.online_id, 256) ||
        !writeCredential(w, user.npsso.view()))
        return false;

    w.u8(user.store ? 1 : 0);
    if (user.store) {
        if (!writeCredential(w, user.store->token.view()))
            return false;
        w.time(user.store->expires_at);
        w.optionalTime(user.store->obtained_at);
    }

    w.u8(user.store_refresh ? 1 : 0);
    if (user.store_refresh) {
        if (!writeCredential(w, user.store_refresh->token.view()))
            return false;
        w.optionalTime(user.store_refresh->obtained_at);
        w.optionalTime(user.store_refresh->expires_at);
    }

    w.u8(user.remote_play ? 1 : 0);
    if (user.remote_play) {
        if (!writeCredential(w, user.remote_play->token.view()))
            return false;
        w.time(user.remote_play->expires_at);
        w.optionalTime(user.remote_play->obtained_at);
    }

    w.u8(user.remote_play_refresh ? 1 : 0);
    if (user.remote_play_refresh) {
        if (!writeCredential(
                w, user.remote_play_refresh->token.view()))
            return false;
        w.optionalTime(user.remote_play_refresh->obtained_at);
        w.optionalTime(user.remote_play_refresh->expires_at);
    }

    w.u8(user.region ? 1 : 0);
    if (user.region) {
        if (!w.str(user.region->country, 32) ||
            !w.str(user.region->language, 32))
            return false;
    }

    const auto& context = user.context;

    w.optionalString(context.legal_country(), 32);
    w.optionalString(context.locale(), 16);

    auto age = context.age();
    w.u8(age.has_value() ? 1 : 0);
    if (age) w.u32(static_cast<uint32_t>(*age));

    w.optionalBool(context.is_child());
    w.optionalTime(context.issued_at());

    w.u8(user.device ? 1 : 0);
    if (user.device && !w.str(user.device->view(), 48))
        return false;

    w.optionalTime(user.npsso_obtained_at);
    w.optionalTime(user.npsso_expires_at);

    return true;
}

auto readSignIn(Reader& r) -> std::optional<SavedSignIn> {
    std::string id;
    std::string onlineId;
    std::string npsso;

    if (!r.str(id, 20) ||
        !r.str(onlineId, 256) ||
        !readCredential(r, npsso))
        return std::nullopt;

    auto account = AccountId::parse(id);

    if (!account || npsso.empty()) {
        wipe(npsso);
        return std::nullopt;
    }

    SavedSignIn user{
        *account,
        std::move(onlineId),
        Npsso(std::string_view(npsso))
    };

    wipe(npsso);

    uint8_t present;

    if (!r.u8(present) || present > 1)
        return std::nullopt;

    if (present) {
        std::string token;
        Time expires;
        std::optional<Time> obtained;

        if (!readCredential(r, token) ||
            !r.time(expires) ||
            !r.optionalTime(obtained)) {
            wipe(token);
            return std::nullopt;
        }

        user.store.emplace(
            AppToken(std::string_view(token)),
            expires,
            obtained);

        wipe(token);
    }

    if (!r.u8(present) || present > 1)
        return std::nullopt;

    if (present) {
        std::string token;
        std::optional<Time> obtained;
        std::optional<Time> expires;

        if (!readCredential(r, token) ||
            !r.optionalTime(obtained) ||
            !r.optionalTime(expires)) {
            wipe(token);
            return std::nullopt;
        }

        user.store_refresh.emplace(
            AppRefreshToken(std::string_view(token)),
            obtained,
            expires);

        wipe(token);
    }

    if (!r.u8(present) || present > 1)
        return std::nullopt;

    if (present) {
        std::string token;
        Time expires;
        std::optional<Time> obtained;

        if (!readCredential(r, token) ||
            !r.time(expires) ||
            !r.optionalTime(obtained)) {
            wipe(token);
            return std::nullopt;
        }

        user.remote_play.emplace(
            BearerToken(std::string_view(token)),
            expires,
            obtained);

        wipe(token);
    }

    if (!r.u8(present) || present > 1)
        return std::nullopt;

    if (present) {
        std::string token;
        std::optional<Time> obtained;
        std::optional<Time> expires;

        if (!readCredential(r, token) ||
            !r.optionalTime(obtained) ||
            !r.optionalTime(expires)) {
            wipe(token);
            return std::nullopt;
        }

        user.remote_play_refresh.emplace(
            RemotePlayRefreshToken(std::string_view(token)),
            obtained,
            expires);

        wipe(token);
    }

    if (!r.u8(present) || present > 1)
        return std::nullopt;

    if (present) {
        Region region;

        if (!r.str(region.country, 32) ||
            !r.str(region.language, 32))
            return std::nullopt;

        user.region = std::move(region);
    }

    AccountContext::Stated stated;

    if (!r.optionalString(stated.legal_country, 32) ||
        !r.optionalString(stated.locale, 16))
        return std::nullopt;

    uint8_t hasAge;

    if (!r.u8(hasAge) || hasAge > 1)
        return std::nullopt;

    if (hasAge) {
        uint32_t age;
        if (!r.u32(age) || age > 150)
            return std::nullopt;
        stated.age = static_cast<int64_t>(age);
    }

    if (!r.optionalBool(stated.is_child) ||
        !r.optionalTime(stated.issued_at))
        return std::nullopt;

    user.context = AccountContext::stating(stated);

    if (!r.u8(present) || present > 1)
        return std::nullopt;

    if (present) {
        std::string device;

        if (!r.str(device, 48))
            return std::nullopt;

        auto parsed = DeviceId::parse(device);
        wipe(device);

        if (!parsed)
            return std::nullopt;

        user.device.emplace(std::move(*parsed));
    }

    if (!r.optionalTime(user.npsso_obtained_at) ||
        !r.optionalTime(user.npsso_expires_at))
        return std::nullopt;

    return user;
}

auto readHomeUsers(ChiakiRecordStore& records)
    -> Expected<std::vector<SavedHomeUser>, CredentialStore::Error> {
    auto name = getRecordName(HomeRecord);

    if (!name)
        return unexpected(CredentialStore::Error::unavailable);

    auto stored = records.read(*name);

    if (!stored) {
        if (stored.error() == StorageError::not_found)
            return std::vector<SavedHomeUser>{};

        return unexpected(CredentialStore::Error::unavailable);
    }

    std::vector<std::byte> plain;

    if (!decrypt(stored->data, plain))
        return unexpected(CredentialStore::Error::unavailable);

    Reader r{plain};
    uint32_t count;

    if (!r.u32(count) || count > MaxUsers) {
        wipe(plain);
        return unexpected(CredentialStore::Error::unavailable);
    }

    std::vector<SavedHomeUser> result;

    for (uint32_t i = 0; i < count; ++i) {
        std::string id;
        std::string username;

        if (!r.str(id, 20) || !r.str(username, 256)) {
            wipe(plain);
            return unexpected(CredentialStore::Error::unavailable);
        }

        auto account = AccountId::parse(id);
        wipe(id);

        if (!account) {
            wipe(username);
            wipe(plain);
            return unexpected(CredentialStore::Error::unavailable);
        }

        result.push_back({*account, std::move(username)});
    }

    const bool valid = r.p == r.b.size();
    wipe(plain);

    if (!valid)
        return unexpected(CredentialStore::Error::unavailable);

    return result;
}

auto writeHomeUsers(ChiakiRecordStore& records,
                    const std::vector<SavedHomeUser>& users)
    -> Expected<void, CredentialStore::Error> {
    auto name = getRecordName(HomeRecord);

    if (!name || users.size() > MaxUsers)
        return unexpected(CredentialStore::Error::unavailable);

    Writer w;
    w.u32(static_cast<uint32_t>(users.size()));

    for (const auto& user : users) {
        if (!w.str(user.account.decimal(), 20) ||
            !w.str(user.name, 256)) {
            wipe(w.b);
            return unexpected(CredentialStore::Error::unavailable);
        }
    }

    std::vector<std::byte> encrypted;

    const bool encryptedOK = encrypt(w.b, encrypted);
    wipe(w.b);

    if (!encryptedOK)
        return unexpected(CredentialStore::Error::unavailable);

    auto result = records.write_atomic(*name, encrypted);
    wipe(encrypted);

    if (!result)
        return unexpected(CredentialStore::Error::unavailable);

    return {};
}

auto readSignIns(ChiakiRecordStore& records)
    -> Expected<std::vector<SavedSignIn>, CredentialStore::Error> {
    auto name = getRecordName(SignInRecord);

    if (!name)
        return unexpected(CredentialStore::Error::unavailable);

    auto stored = records.read(*name);

    if (!stored) {
        if (stored.error() == StorageError::not_found)
            return std::vector<SavedSignIn>{};

        return unexpected(CredentialStore::Error::unavailable);
    }

    std::vector<std::byte> plain;

    if (!decrypt(stored->data, plain))
        return unexpected(CredentialStore::Error::unavailable);

    Reader r{plain};

    uint32_t version;
    uint32_t count;

    if (!r.u32(version) || version != 1 ||
        !r.u32(count) || count > MaxUsers) {
        wipe(plain);
        return unexpected(CredentialStore::Error::unavailable);
    }

    std::vector<SavedSignIn> result;
    result.reserve(count);

    for (uint32_t i = 0; i < count; ++i) {
        auto user = readSignIn(r);

        if (!user) {
            wipe(plain);
            return unexpected(CredentialStore::Error::unavailable);
        }

        result.push_back(std::move(*user));
    }

    const bool valid = r.p == r.b.size();
    wipe(plain);

    if (!valid)
        return unexpected(CredentialStore::Error::unavailable);

    return result;
}

auto writeSignIns(ChiakiRecordStore& records,
                  const std::vector<SavedSignIn>& users)
    -> Expected<void, CredentialStore::Error> {
    auto name = getRecordName(SignInRecord);

    if (!name || users.size() > MaxUsers)
        return unexpected(CredentialStore::Error::unavailable);

    Writer w;
    w.u32(1);
    w.u32(static_cast<uint32_t>(users.size()));

    for (const auto& user : users) {
        if (!writeSignIn(w, user)) {
            wipe(w.b);
            return unexpected(CredentialStore::Error::unavailable);
        }
    }

    std::vector<std::byte> encrypted;

    const bool encryptedOK = encrypt(w.b, encrypted);
    wipe(w.b);

    if (!encryptedOK)
        return unexpected(CredentialStore::Error::unavailable);

    auto result = records.write_atomic(*name, encrypted);
    wipe(encrypted);

    if (!result)
        return unexpected(CredentialStore::Error::unavailable);

    return {};
}

} // namespace

ChiakiCredentialStore::ChiakiCredentialStore(ChiakiRecordStore& records)
    : records_(records) {}

auto ChiakiCredentialStore::load_home_users()
    -> Expected<std::vector<SavedHomeUser>, CredentialStore::Error> {
    std::lock_guard lock(mutex_);
    return readHomeUsers(records_);
}

auto ChiakiCredentialStore::save(const SavedHomeUser& user)
    -> Expected<void, CredentialStore::Error> {
    std::lock_guard lock(mutex_);

    auto loaded = readHomeUsers(records_);

    if (!loaded)
        return unexpected(CredentialStore::Error::unavailable);

    auto users = std::move(*loaded);

    auto it = std::find_if(
        users.begin(), users.end(),
        [&](const auto& item) {
            return item.account == user.account;
        });

    if (it == users.end()) {
        if (users.size() >= MaxUsers)
            return unexpected(CredentialStore::Error::unavailable);

        users.push_back(user);
    } else {
        *it = user;
    }

    return writeHomeUsers(records_, users);
}

auto ChiakiCredentialStore::load_saved_users()
    -> Expected<std::vector<SavedSignIn>, CredentialStore::Error> {
    std::lock_guard lock(mutex_);
    return readSignIns(records_);
}

auto ChiakiCredentialStore::save(const SavedSignIn& user)
    -> Expected<void, CredentialStore::Error> {
    std::lock_guard lock(mutex_);

    auto loaded = readSignIns(records_);

    if (!loaded)
        return unexpected(CredentialStore::Error::unavailable);

    auto users = std::move(*loaded);

    auto it = std::find_if(
        users.begin(), users.end(),
        [&](const auto& item) {
            return item.account == user.account;
        });

    if (it == users.end()) {
        if (users.size() >= MaxUsers)
            return unexpected(CredentialStore::Error::unavailable);

        users.push_back(user.clone());
    } else {
        *it = user.clone();
    }

    return writeSignIns(records_, users);
}

auto ChiakiCredentialStore::remove(AccountId account)
    -> Expected<void, CredentialStore::Error> {
    std::lock_guard lock(mutex_);

    auto homes = readHomeUsers(records_);
    if (!homes)
        return unexpected(CredentialStore::Error::unavailable);

    auto signIns = readSignIns(records_);
    if (!signIns)
        return unexpected(CredentialStore::Error::unavailable);

    auto& homeUsers = *homes;
    auto& signedUsers = *signIns;

    homeUsers.erase(
        std::remove_if(
            homeUsers.begin(), homeUsers.end(),
            [&](const auto& user) {
                return user.account == account;
            }),
        homeUsers.end());

    signedUsers.erase(
        std::remove_if(
            signedUsers.begin(), signedUsers.end(),
            [&](const auto& user) {
                return user.account == account;
            }),
        signedUsers.end());

    auto homeResult = writeHomeUsers(records_, homeUsers);

    if (!homeResult)
        return unexpected(CredentialStore::Error::unavailable);

    auto signInResult = writeSignIns(records_, signedUsers);

    if (!signInResult)
        return unexpected(CredentialStore::Error::unavailable);

    return {};
}

} // namespace nyxian
