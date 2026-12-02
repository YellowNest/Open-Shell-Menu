#pragma once
#include <cstdint>

namespace shell_doctor {
using Status = std::uint32_t;
using SessionHandle = std::uint64_t;
constexpr Status success = 0;
constexpr Status already_exists = 183;
constexpr Status more_data = 234;
constexpr Status not_found = 4201;

// A backend must outlive the session and expose noexcept start/stop methods.
// A failed start must never confer ownership, even if it writes a handle.
template<class Backend>
class OwnedSession final {
public:
    explicit OwnedSession(Backend& backend) noexcept : backend_(backend) {}
    ~OwnedSession() noexcept { (void)stop(); }
    OwnedSession(const OwnedSession&) = delete;
    OwnedSession& operator=(const OwnedSession&) = delete;
    OwnedSession(OwnedSession&&) = delete;
    OwnedSession& operator=(OwnedSession&&) = delete;

    Status start() noexcept {
        if (owned_) return already_exists;
        SessionHandle candidate = 0;
        const auto status = backend_.start(candidate);
        if (status == success) { handle_ = candidate; owned_ = true; }
        return status;
    }
    Status stop() noexcept {
        if (!owned_) return success;
        const auto status = backend_.stop(handle_);
        // ControlTrace STOP may report MORE_DATA after it has already stopped.
        if (status == success || status == more_data || status == not_found) {
            owned_ = false;
            handle_ = 0;
        }
        return status;
    }
    bool owns() const noexcept { return owned_; }
    template<class Stats>
    Status query(Stats& stats) noexcept {
        return owned_ ? backend_.query(handle_, stats) : not_found;
    }
private:
    Backend& backend_;
    SessionHandle handle_ = 0;
    bool owned_ = false;
};
}
