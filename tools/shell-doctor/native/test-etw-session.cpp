#include "etw-test-backend.h"
int main() {
    try {
        unsigned checks = 0;
        const auto check = [&](bool ok, const char* message) {
            if (!ok) throw std::runtime_error(message);
            ++checks;
        };
        const auto name = uniqueName();
        WindowsBackend backend(name);
        Stats stats;
        {
            OwnedSession<WindowsBackend> owner(backend);
            const auto start = owner.start();
            if (start != success) throw std::runtime_error("StartTraceW failed: " + std::to_string(start));
            check(owner.owns(), "owner acquired");
            check(!backend.finalStats().has_value(), "no final stats before stop");
            check(owner.query(stats) == success, "query active ETW session");
            check((stats.mode & EVENT_TRACE_REAL_TIME_MODE) != 0, "real-time mode");
            {
                WindowsBackend duplicate(name);
                OwnedSession<WindowsBackend> collision(duplicate);
                check(collision.start() == already_exists, "duplicate name refused");
                check(!collision.owns(), "duplicate does not acquire ownership");
            }
            check(owner.query(stats) == success, "duplicate did not stop owner");
            check(owner.stop() == success, "explicit stop");
            check(!owner.owns(), "ownership released");
            check(backend.finalStats().has_value(), "explicit stop records final stats");
            check(backend.queryByName() == not_found, "session no longer exists");
            check(owner.start() == success, "second start");
            check(!backend.finalStats().has_value(), "restart clears previous stats");
        }
        check(backend.queryByName() == not_found, "scope cleanup removed session");
        check(backend.finalStats().has_value(), "scope cleanup records final stats");
        std::cout << checks << " native ETW session assertions passed\n";
        return 0;
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
