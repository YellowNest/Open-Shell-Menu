#include "owned-session.h"
#include <iostream>
#include <stdexcept>
#include <type_traits>
using namespace shell_doctor;
struct Fake {
    Status startStatus = success, stopStatus = success, queryStatus = success;
    unsigned starts = 0, stops = 0, queries = 0;
    SessionHandle lastStop = 0, lastQuery = 0;
    Status start(SessionHandle& h) noexcept { ++starts; h = 91; return startStatus; }
    Status stop(SessionHandle h) noexcept { ++stops; lastStop = h; return stopStatus; }
    Status query(SessionHandle h, unsigned& result) noexcept {
        ++queries; lastQuery = h; result = 5; return queryStatus;
    }
};
int main() {
    static_assert(!std::is_copy_constructible_v<OwnedSession<Fake>>);
    static_assert(!std::is_move_constructible_v<OwnedSession<Fake>>);
    unsigned checks = 0;
    const auto check = [&](bool ok, const char* message) {
        if (!ok) throw std::runtime_error(message);
        ++checks;
    };
    Fake b;
    {
        OwnedSession<Fake> s(b);
        unsigned stats = 0;
        check(s.query(stats) == not_found && b.queries == 0, "no query before start");
        check(s.stop() == success && b.stops == 0, "no stop before start");
        b.startStatus = already_exists;
        check(s.start() == already_exists && !s.owns(), "collision does not confer ownership");
        check(s.stop() == success && b.stops == 0, "collision not stopped");
        b.startStatus = success;
        check(s.start() == success && s.owns(), "successful start");
        check(s.start() == already_exists && b.starts == 2, "double start suppressed");
        check(s.query(stats) == success && stats == 5 && b.lastQuery == 91, "query owned handle");
        b.stopStatus = 5;
        check(s.stop() == 5 && s.owns(), "failed stop retains ownership");
        b.stopStatus = success;
        check(s.stop() == success && !s.owns() && b.lastStop == 91, "retry stops own handle");
        check(s.stop() == success && b.stops == 2, "idempotent stop");
        check(s.start() == success, "reuse after stop");
        b.stopStatus = more_data;
        check(s.stop() == more_data && !s.owns(), "more data is terminal");
        check(s.start() == success, "restart after more data");
        b.stopStatus = not_found;
        check(s.stop() == not_found && !s.owns(), "already stopped is terminal");
        b.stopStatus = success;
        check(s.start() == success, "start before scope exit");
    }
    check(b.stops == 5 && b.lastStop == 91, "scope exit cleanup");
    Fake failed;
    failed.startStatus = 5;
    { OwnedSession<Fake> s(failed); check(s.start() == 5 && !s.owns(), "access denied"); }
    check(failed.stops == 0, "failed start destructor must not stop");
    Fake unwind;
    try { OwnedSession<Fake> s(unwind); check(s.start() == success, "start before unwind"); throw 1; }
    catch (int) {}
    check(unwind.stops == 1, "exception cleanup");
    std::cout << checks << " session ownership assertions passed\n";
}
