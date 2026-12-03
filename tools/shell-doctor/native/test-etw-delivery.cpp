// Real ETW transport smoke test. Only a fresh per-run synthetic provider is enabled.
#include "etw-test-backend.h"
#include <evntcons.h>
#include "trace-buffer.h"
#include "capture-loss.h"
#include <atomic>
#include <chrono>
#include <cstring>
#include <thread>

namespace {
constexpr ULONG eventCount = 8;
struct TestRecord {
    std::uint64_t qpc;
    std::uint32_t payload;
};
struct Capture {
    explicit Capture(const GUID& id) : provider(id), records(eventCount), bounded(eventCount - 1) {}
    GUID provider;
    DWORD pid = GetCurrentProcessId();
    TraceBuffer<TestRecord> records;
    TraceBuffer<TestRecord> bounded; // Deliberately undersized; exercises real callback overflow.
    std::atomic<unsigned> received{0};
    unsigned invalid = 0;
};
void WINAPI receive(PEVENT_RECORD record) noexcept {
    if (!record || !record->UserContext) return;
    auto& capture = *static_cast<Capture*>(record->UserContext);
    const auto& h = record->EventHeader;
    if (!IsEqualGUID(h.ProviderId, capture.provider)) return;
    if (h.ProcessId != capture.pid || h.EventDescriptor.Id != 1 ||
        h.EventDescriptor.Version != 0 || !record->UserData ||
        record->UserDataLength != sizeof(std::uint32_t) || h.TimeStamp.QuadPart < 0) {
        ++capture.invalid;
        return;
    }
    std::uint32_t value = 0;
    std::memcpy(&value, record->UserData, sizeof(value));
    const TestRecord item{static_cast<std::uint64_t>(h.TimeStamp.QuadPart), value};
    (void)capture.bounded.append(item);
    if (capture.records.append(item))
        capture.received.fetch_add(1, std::memory_order_release);
}
class Provider {
public:
    explicit Provider(const GUID& guid) {
        const auto status = EventRegister(&guid, nullptr, nullptr, &handle_);
        if (status != ERROR_SUCCESS) throw std::runtime_error("EventRegister: " + std::to_string(status));
    }
    ~Provider() { (void)EventUnregister(handle_); }
    Provider(const Provider&) = delete;
    Provider& operator=(const Provider&) = delete;
    ULONG emit(std::uint32_t value) const noexcept {
        EVENT_DESCRIPTOR descriptor{};
        descriptor.Id = 1;
        descriptor.Level = TRACE_LEVEL_INFORMATION;
        descriptor.Keyword = 1;
        EVENT_DATA_DESCRIPTOR data{};
        EventDataDescCreate(&data, &value, static_cast<ULONG>(sizeof(value)));
        return EventWrite(handle_, &descriptor, 1, &data);
    }
private:
    REGHANDLE handle_ = 0;
};
class Consumer {
public:
    Consumer(std::wstring& name, Capture& capture) {
        log_.LoggerName = name.data();
        log_.ProcessTraceMode = PROCESS_TRACE_MODE_REAL_TIME | PROCESS_TRACE_MODE_EVENT_RECORD |
                                PROCESS_TRACE_MODE_RAW_TIMESTAMP;
        log_.EventRecordCallback = receive;
        log_.Context = &capture;
        handle_ = OpenTraceW(&log_);
        if (handle_ == INVALID_PROCESSTRACE_HANDLE)
            throw std::runtime_error("OpenTraceW: " + std::to_string(GetLastError()));
    }
    ~Consumer() { (void)close(); }
    Consumer(const Consumer&) = delete;
    Consumer& operator=(const Consumer&) = delete;
    TRACEHANDLE handle() const noexcept { return handle_; }
    ULONG close() noexcept {
        if (handle_ == INVALID_PROCESSTRACE_HANDLE) return ERROR_SUCCESS;
        const auto status = CloseTrace(handle_);
        if (status == ERROR_SUCCESS || status == ERROR_CTX_CLOSE_PENDING)
            handle_ = INVALID_PROCESSTRACE_HANDLE;
        return status;
    }
private:
    EVENT_TRACE_LOGFILEW log_{};
    TRACEHANDLE handle_ = INVALID_PROCESSTRACE_HANDLE;
};
}
int main() {
    try {
        unsigned checks = 0;
        const auto check = [&](bool ok, const char* message) {
            if (!ok) throw std::runtime_error(message);
            ++checks;
        };
        GUID guid{};
        if (FAILED(CoCreateGuid(&guid))) throw std::runtime_error("CoCreateGuid failed");
        auto name = uniqueName();
        Capture capture(guid);
        Provider provider(guid);
        WindowsBackend backend(name);
        OwnedSession<WindowsBackend> session(backend);
        const auto started = session.start();
        if (started != success) throw std::runtime_error("StartTraceW: " + std::to_string(started));
        Consumer consumer(name, capture);
        const auto enabled = backend.enableTestProvider(guid);
        if (enabled != success) throw std::runtime_error("EnableTraceEx2: " + std::to_string(enabled));
        LARGE_INTEGER origin{}, frequency{};
        check(QueryPerformanceFrequency(&frequency) != FALSE && frequency.QuadPart > 0, "QPC frequency");
        check(QueryPerformanceCounter(&origin) != FALSE && origin.QuadPart >= 0, "QPC origin");
        ULONG processed = ERROR_GEN_FAILURE;
        const auto trace = consumer.handle();
        std::thread reader([&] {
            auto h = trace;
            processed = ProcessTrace(&h, 1, nullptr, nullptr);
        });
        // Do not throw until the controller has stopped and the reader has joined.
        ULONG writeStatus = ERROR_SUCCESS;
        for (std::uint32_t i = 0; i < eventCount; ++i) {
            const auto status = provider.emit(i);
            if (status != ERROR_SUCCESS) { writeStatus = status; break; }
        }
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(8);
        while (writeStatus == ERROR_SUCCESS &&
               capture.received.load(std::memory_order_acquire) < eventCount &&
               std::chrono::steady_clock::now() < deadline)
            Sleep(20);
        Stats stats{};
        const auto queried = session.query(stats);
        const auto stopped = session.stop();
        if (stopped != success) (void)consumer.close(); // unblock on failure
        reader.join(); // callback context and storage remain alive until here
        const auto closed = consumer.close();
        check(writeStatus == ERROR_SUCCESS, "synthetic EventWrite");
        check(queried == success, "query capture stats");
        check(stopped == success, "stop owned trace");
        check(processed == ERROR_SUCCESS, "ProcessTrace completed");
        check(closed == ERROR_SUCCESS, "close consumer");
        check(backend.queryByName() == not_found, "session cleanup");
        check(capture.invalid == 0, "matching event payloads valid");
        check(capture.records.size() == eventCount, "all synthetic events delivered");
        check(capture.records.dropped() == 0, "no application buffer overflow");
        check(capture.bounded.size() == eventCount - 1, "bounded capture retains capacity");
        check(capture.bounded.dropped() == 1, "bounded capture reports exactly one application drop");
        for (std::size_t i = 0; i < capture.bounded.size(); ++i) {
            const auto& retained = capture.bounded.data()[i];
            const auto& original = capture.records.data()[i];
            check(retained.qpc == original.qpc && retained.payload == original.payload,
                  "overflow preserves the retained prefix");
        }
        check(stats.eventsLost == 0 && stats.realtimeBuffersLost == 0, "no loss reported before stop");
        const auto finalStats = backend.finalStats();
        check(finalStats.has_value(), "final ETW statistics available");
        check(finalStats->eventsLost == 0, "no final ETW event loss");
        check(finalStats->realtimeBuffersLost == 0, "no final ETW real-time buffer loss");
        const auto loss = summarizeLoss(processed == ERROR_SUCCESS, finalStats->eventsLost,
                                        finalStats->realtimeBuffersLost, capture.invalid, capture.records.dropped());
        check(loss.lostEvents == 0 && !loss.truncated, "complete final capture");
        const auto boundedLoss = summarizeLoss(processed == ERROR_SUCCESS, finalStats->eventsLost,
                                        finalStats->realtimeBuffersLost, capture.invalid, capture.bounded.dropped());
        check(boundedLoss.lostEvents == 0 && boundedLoss.truncated, "application loss distinct from ETW loss");
        unsigned seen = 0;
        for (std::size_t i = 0; i < capture.records.size(); ++i) {
            const auto& r = capture.records.data()[i];
            check(r.payload < eventCount, "payload range");
            const auto bit = 1u << r.payload;
            check((seen & bit) == 0, "payload unique");
            seen |= bit;
            std::uint64_t us = 0;
            check(qpcOffsetUs(r.qpc, static_cast<std::uint64_t>(origin.QuadPart),
                              static_cast<std::uint64_t>(frequency.QuadPart),
                              max_capture_us, us), "raw QPC timestamp");
        }
        check(seen == ((1u << eventCount) - 1u), "payload coverage");
        std::cout << checks << " native ETW delivery assertions passed\n";
        return 0;
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
