#import "ChiakiKeychain.hpp"
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include <cstring>
namespace nyxian {
namespace {
NSString *const Service = @"com.example.NyxianRemote.ChiakiCredentials";
NSString *const Account = @"credential-encryption-key";
bool readKey(ChiakiKeychain::Key& key) {
 NSDictionary *q = @{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword, (__bridge id)kSecAttrService:Service, (__bridge id)kSecAttrAccount:Account, (__bridge id)kSecReturnData:@YES, (__bridge id)kSecMatchLimit:(__bridge id)kSecMatchLimitOne};
 CFTypeRef r=nullptr; OSStatus s=SecItemCopyMatching((__bridge CFDictionaryRef)q,&r); if(s!=errSecSuccess||!r)return false;
 NSData *d=CFBridgingRelease(r); if(d.length!=ChiakiKeychain::KeySize)return false; std::memcpy(key.data(),d.bytes,key.size()); return true;
}
bool createKey(ChiakiKeychain::Key& key) {
 if(SecRandomCopyBytes(kSecRandomDefault,key.size(),reinterpret_cast<uint8_t*>(key.data()))!=errSecSuccess)return false;
 NSData *d=[NSData dataWithBytes:key.data() length:key.size()];
 NSDictionary *item=@{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword, (__bridge id)kSecAttrService:Service, (__bridge id)kSecAttrAccount:Account, (__bridge id)kSecAttrAccessible:(__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, (__bridge id)kSecValueData:d};
 OSStatus s=SecItemAdd((__bridge CFDictionaryRef)item,nullptr); return s==errSecDuplicateItem?readKey(key):s==errSecSuccess;
}
}
bool ChiakiKeychain::loadOrCreateKey(Key& key){return readKey(key)||createKey(key);}
bool ChiakiKeychain::deleteKey(){NSDictionary *q=@{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword, (__bridge id)kSecAttrService:Service, (__bridge id)kSecAttrAccount:Account}; OSStatus s=SecItemDelete((__bridge CFDictionaryRef)q); return s==errSecSuccess||s==errSecItemNotFound;}
}
