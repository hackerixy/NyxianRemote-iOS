#pragma once

#include "../include/libchiaking/detail/consoles/console_store.hpp"
#include <mutex>

namespace nyxian {
class ChiakiConsoleStore final : public libchiaking::consoles::ConsoleStore {
public:
    auto load_saved_consoles() -> libchiaking::Expected<Saved, Error> override;
    auto save(const libchiaking::consoles::SavedConsole& console) -> libchiaking::Expected<void, Error> override;
    auto save(const libchiaking::consoles::SavedPairing& pairing) -> libchiaking::Expected<void, Error> override;
    auto remove_pairing(libchiaking::AccountId account, libchiaking::consoles::HardwareId console) -> libchiaking::Expected<void, Error> override;
    auto remove_console(libchiaking::consoles::HardwareId console) -> libchiaking::Expected<void, Error> override;
private:
    std::mutex mutex_;
};
}
