#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <evntrace.h>
#include <objbase.h>
#include "owned-session.h"
#include <cstddef>
#include <iostream>
#include <stdexcept>
#include <string>
#include <utility>
using namespace shell_doctor;
static_assert(already_exists == ERROR_ALREADY_EXISTS);
static_assert(more_data == ERROR_MORE_DATA);
static_assert(not_found == ERROR_WMI_INSTANCE_NOT_FOUND);

struct PropertyBuffer {
    EVENT_TRACE_PROPERTIES props{};
    wchar_t loggerName[1024]{};
    wchar_t logFileName[1024]{};
    explicit PropertyBuffer(bool starting) noexcept {
        props.Wnode.BufferSize = static_cast<ULONG>(sizeof(*this));
        props.Wnode.Flags = WNODE_FLAG_TRACED_GUID;
        props.LoggerNameOffset = static_cast<ULONG>(offsetof(PropertyBuffer, loggerName));
        props.LogFileNameOffset = starting ? 0u : static_cast<ULONG>(offsetof(PropertyBuffer, logFileName));
        if (starting) {
            props.Wnode.ClientContext = 1; // QPC clock
            props.BufferSize = 64;
            props.MinimumBuffers = 2;
            props.MaximumBuffers = 8; // request; ETW may adjust the effective bounds
            props.FlushTimer = 1;
            props.LogFileMode = EVENT_TRACE_REAL_TIME_MODE;
        }
    }
};
struct Stats {
    ULONG mode = 0, eventsLost = 0, realtimeBuffersLost = 0;
};
class WindowsBackend final {
public:
    explicit WindowsBackend(std::wstring name) : name_(std::move(name)) {}
    Status start(SessionHandle& handle) noexcept {
        PropertyBuffer p(true);
        TRACEHANDLE h = 0;
        const auto result = StartTraceW(&h, name_.c_str(), &p.props);
        if (result == ERROR_SUCCESS) handle = static_cast<SessionHandle>(h);
        return result;
    }
    Status stop(SessionHandle handle) noexcept {
        PropertyBuffer p(false);
        return ControlTraceW(static_cast<TRACEHANDLE>(handle), nullptr, &p.props, EVENT_TRACE_CONTROL_STOP);
    }
    Status query(SessionHandle handle, Stats& stats) noexcept {
        PropertyBuffer p(false);
        const auto status = ControlTraceW(static_cast<TRACEHANDLE>(handle), nullptr, &p.props, EVENT_TRACE_CONTROL_QUERY);
        if (status == ERROR_SUCCESS) {
            stats = {p.props.LogFileMode, p.props.EventsLost, p.props.RealTimeBuffersLost};
        }
        return status;
    }
    Status queryByName() const noexcept {
        PropertyBuffer p(false);
        return ControlTraceW(0, name_.c_str(), &p.props, EVENT_TRACE_CONTROL_QUERY);
    }
private:
    std::wstring name_;
};
std::wstring uniqueName() {
    GUID id{};
    if (FAILED(CoCreateGuid(&id))) throw std::runtime_error("CoCreateGuid failed");
    wchar_t buffer[40]{};
    if (!StringFromGUID2(id, buffer, 40)) throw std::runtime_error("StringFromGUID2 failed");
    return std::wstring(L"ShellDoctor-Research-") + buffer;
}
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
            check(backend.queryByName() == not_found, "session no longer exists");
            check(owner.start() == success, "second start");
        }
        check(backend.queryByName() == not_found, "scope cleanup removed session");
        std::cout << checks << " native ETW session assertions passed\n";
        return 0;
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
