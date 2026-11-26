#pragma once
#include "../include/libchiaking/detail/users/credential_store.hpp"
#include "ChiakiRecordStore.hpp"
#include <mutex>
namespace nyxian {
class ChiakiCredentialStore final : public libchiaking::users::CredentialStore {
public:
 explicit ChiakiCredentialStore(ChiakiRecordStore& records);
 auto load_saved_users() -> libchiaking::Expected<std::vector<libchiaking::users::SavedSignIn>, libchiaking::users::CredentialStore::Error> override;
 auto load_home_users() -> libchiaking::Expected<std::vector<libchiaking::users::SavedHomeUser>, libchiaking::users::CredentialStore::Error> override;
 auto save(const libchiaking::users::SavedSignIn& user) -> libchiaking::Expected<void, libchiaking::users::CredentialStore::Error> override;
 auto save(const libchiaking::users::SavedHomeUser& user) -> libchiaking::Expected<void, libchiaking::users::CredentialStore::Error> override;
 auto remove(libchiaking::AccountId account) -> libchiaking::Expected<void, libchiaking::users::CredentialStore::Error> override;
private:
 ChiakiRecordStore& records_;
 std::mutex mutex_;
};
}
