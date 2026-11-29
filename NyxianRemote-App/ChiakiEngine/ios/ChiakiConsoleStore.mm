#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include "ChiakiConsoleStore.hpp"
#include <algorithm>
#include <array>
#include <cstring>
#include <string>
#include <string_view>

using namespace libchiaking;
using namespace libchiaking::consoles;

namespace {
NSString *const service = @"com.example.NyxianRemote.chiaki.consoles";
NSString *const account = @"paired-consoles-v1";

NSData *readBlob() {
    NSDictionary *q = @{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,
                        (__bridge id)kSecAttrService:service,
                        (__bridge id)kSecAttrAccount:account,
                        (__bridge id)kSecReturnData:@YES,
                        (__bridge id)kSecMatchLimit:(__bridge id)kSecMatchLimitOne};
    CFTypeRef result = nullptr;
    OSStatus s = SecItemCopyMatching((__bridge CFDictionaryRef)q, &result);
    if (s != errSecSuccess || !result) return [NSData data];
    return CFBridgingRelease(result);
}
bool writeBlob(NSData *data) {
    NSDictionary *q = @{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,
                        (__bridge id)kSecAttrService:service,
                        (__bridge id)kSecAttrAccount:account};
    NSDictionary *attributes = @{
        (__bridge id)kSecValueData:data
    };
    OSStatus update = SecItemUpdate((__bridge CFDictionaryRef)q,
                                    (__bridge CFDictionaryRef)attributes);
    if (update == errSecSuccess) return true;
    if (update != errSecItemNotFound) return false;
    NSMutableDictionary *add = [q mutableCopy];
    add[(__bridge id)kSecValueData] = data;
    add[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleWhenUnlockedThisDeviceOnly;
    return SecItemAdd((__bridge CFDictionaryRef)add, nullptr) == errSecSuccess;
}
NSString *ns(std::string_view s) { return [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSUTF8StringEncoding] ?: @""; }
std::string st(id value) { if (![value isKindOfClass:NSString.class]) return {}; const char *p=[value UTF8String]; return p ? p : ""; }
NSDictionary *loadJSON() {
    NSData *d = readBlob();
    if (!d.length) return @{ @"consoles":@[], @"pairings":@[] };
    id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:nil];
    return [obj isKindOfClass:NSDictionary.class] ? obj : @{ @"consoles":@[], @"pairings":@[] };
}
bool saveJSON(NSDictionary *obj) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
    return d && writeBlob(d);
}
NSData *decode64(id value) { return [value isKindOfClass:NSString.class] ? [[NSData alloc] initWithBase64EncodedString:value options:0] : nil; }
NSString *encode64(const std::byte *p, size_t n) { return [[NSData dataWithBytes:p length:n] base64EncodedStringWithOptions:0]; }
}

namespace nyxian {
auto ChiakiConsoleStore::load_saved_consoles() -> Expected<Saved, Error> {
    std::lock_guard lock(mutex_);
    @autoreleasepool {
        NSDictionary *root=loadJSON(); Saved saved;
        NSArray *consoles=root[@"consoles"];
        for (NSDictionary *row in consoles) {
            auto hw=HardwareId::parse(st(row[@"hardware"]));
            int family=[row[@"family"] respondsToSelector:@selector(intValue)] ? [row[@"family"] intValue] : -1;
            if (!hw || family < 0 || family > 3) continue;
            Firmware fw{static_cast<Firmware::Family>(family)};
            int source=[row[@"source"] respondsToSelector:@selector(intValue)] ? [row[@"source"] intValue] : 0;
            auto name = source == 0 ? std::optional<ConsoleName>{ConsoleName::of(Generation::ps5)} : ConsoleName::create(st(row[@"name"]), static_cast<ConsoleName::Source>(source));
            if (!name) name=ConsoleName::of(Generation::ps5);
            std::optional<Host> host;
            std::string hostText=st(row[@"host"]);
            if (!hostText.empty()) { auto h=Host::create(hostText, Generation::ps5); if (h) host=*h; }
            saved.consoles.push_back(SavedConsole{*hw,fw,*name,host});
        }
        NSArray *pairings=root[@"pairings"];
        for (NSDictionary *row in pairings) {
            auto accountID=AccountId::parse(st(row[@"account"]));
            auto hw=HardwareId::parse(st(row[@"hardware"]));
            NSData *reg=decode64(row[@"registration"]), *rp=decode64(row[@"remotePlay"]);
            if (!accountID || !hw || reg.length != PairingKeys::registration_key_size || rp.length != PairingKeys::remote_play_key_size) continue;
            std::array<std::byte,PairingKeys::registration_key_size> r{};
            std::array<std::byte,PairingKeys::remote_play_key_size> p{};
            memcpy(r.data(),reg.bytes,r.size()); memcpy(p.data(),rp.bytes,p.size());
            uint32_t keyType=[row[@"keyType"] respondsToSelector:@selector(unsignedIntValue)] ? [row[@"keyType"] unsignedIntValue] : 0;
            auto keys=PairingKeys::create(r,p,keyType); if (!keys) continue;
            std::optional<DeviceUid> uid; auto uidText=st(row[@"deviceUID"]); if (!uidText.empty()) uid=DeviceUid::parse(uidText);
            saved.pairings.push_back(SavedPairing{*accountID,*hw,std::move(*keys),uid});
        }
        return saved;
    }
}
auto ChiakiConsoleStore::save(const SavedConsole& console) -> Expected<void, Error> {
    std::lock_guard lock(mutex_); @autoreleasepool {
        NSMutableDictionary *root=[loadJSON() mutableCopy]; NSMutableArray *rows=[root[@"consoles"] mutableCopy] ?: [NSMutableArray array];
        NSString *hardware=ns(console.hardware_id.text());
        NSIndexSet *matches=[rows indexesOfObjectsPassingTest:^BOOL(NSDictionary *r, NSUInteger, BOOL *) { return [r[@"hardware"] isEqual:hardware]; }];
        [rows removeObjectsAtIndexes:matches];
        NSString *host=console.last_address ? ns(console.last_address->text()) : @"";
        NSDictionary *row=@{@"hardware":hardware,@"family":@(static_cast<int>(console.firmware.family())),@"name":ns(console.name.text()),@"source":@(static_cast<int>(console.name.source())),@"host":host};
        [rows addObject:row]; root[@"consoles"]=rows;
        if (!saveJSON(root)) return unexpected(Error::unavailable);
        return {};
    }
}
auto ChiakiConsoleStore::save(const SavedPairing& pairing) -> Expected<void, Error> {
    std::lock_guard lock(mutex_); @autoreleasepool {
        NSMutableDictionary *root=[loadJSON() mutableCopy]; NSMutableArray *rows=[root[@"pairings"] mutableCopy] ?: [NSMutableArray array];
        NSString *hardware=ns(pairing.console.text()), *accountID=ns(pairing.account.decimal());
        NSIndexSet *matches=[rows indexesOfObjectsPassingTest:^BOOL(NSDictionary *r, NSUInteger, BOOL *) { return [r[@"hardware"] isEqual:hardware] && [r[@"account"] isEqual:accountID]; }];
        [rows removeObjectsAtIndexes:matches];
        auto reg=pairing.keys.registration_key(); auto rp=pairing.keys.remote_play_key();
        NSDictionary *row=@{@"hardware":hardware,@"account":accountID,@"registration":encode64(reg.data(),reg.size()),@"remotePlay":encode64(rp.data(),rp.size()),@"keyType":@(pairing.keys.key_type()),@"deviceUID":pairing.device_uid ? ns(pairing.device_uid->text()) : @""};
        [rows addObject:row]; root[@"pairings"]=rows;
        if (!saveJSON(root)) return unexpected(Error::unavailable);
        return {};
    }
}
auto ChiakiConsoleStore::remove_pairing(AccountId accountID, HardwareId console) -> Expected<void, Error> {
    std::lock_guard lock(mutex_); @autoreleasepool {
        NSMutableDictionary *root=[loadJSON() mutableCopy]; NSMutableArray *rows=[root[@"pairings"] mutableCopy] ?: [NSMutableArray array];
        NSString *hardware=ns(console.text()), *accountText=ns(accountID.decimal());
        NSIndexSet *matches=[rows indexesOfObjectsPassingTest:^BOOL(NSDictionary *r, NSUInteger, BOOL *) { return [r[@"hardware"] isEqual:hardware] && [r[@"account"] isEqual:accountText]; }];
        [rows removeObjectsAtIndexes:matches]; root[@"pairings"]=rows;
        if (!saveJSON(root)) return unexpected(Error::unavailable);
        return {};
    }
}
auto ChiakiConsoleStore::remove_console(HardwareId console) -> Expected<void, Error> {
    std::lock_guard lock(mutex_); @autoreleasepool {
        NSMutableDictionary *root=[loadJSON() mutableCopy]; NSString *hardware=ns(console.text());
        NSMutableArray *cs=[root[@"consoles"] mutableCopy] ?: [NSMutableArray array]; NSMutableArray *ps=[root[@"pairings"] mutableCopy] ?: [NSMutableArray array];
        NSIndexSet *ci=[cs indexesOfObjectsPassingTest:^BOOL(NSDictionary *r, NSUInteger, BOOL *) { return [r[@"hardware"] isEqual:hardware]; }];
        NSIndexSet *pi=[ps indexesOfObjectsPassingTest:^BOOL(NSDictionary *r, NSUInteger, BOOL *) { return [r[@"hardware"] isEqual:hardware]; }];
        [cs removeObjectsAtIndexes:ci]; [ps removeObjectsAtIndexes:pi]; root[@"consoles"]=cs; root[@"pairings"]=ps;
        if (!saveJSON(root)) return unexpected(Error::unavailable);
        return {};
    }
}
}
