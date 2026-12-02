#include "trace-buffer.h"
#include <iostream>
#include <stdexcept>
using namespace shell_doctor;
struct Record { std::uint64_t timestamp; std::uint32_t pid; };
int main() {
    unsigned checks = 0;
    const auto check = [&](bool ok, const char* message) {
        if (!ok) throw std::runtime_error(message);
        ++checks;
    };
    TraceBuffer<Record> buffer(max_capture_records);
    check(buffer.size() == 0 && buffer.dropped() == 0, "empty");
    const auto* address = buffer.data();
    for (std::size_t i = 0; i < max_capture_records; ++i)
        check(buffer.append({i, 42}), "append within capacity");
    check(!buffer.append({99999, 99}), "first overflow");
    check(!buffer.append({99999, 99}), "second overflow");
    check(buffer.size() == max_capture_records && buffer.dropped() == 2, "loss accounting");
    check(buffer.data() == address, "stable storage");
    for (std::size_t i = 0; i < max_capture_records; ++i)
        check(buffer.data()[i].timestamp == i && buffer.data()[i].pid == 42, "preserved record");
    for (const auto cap : {std::size_t{0}, max_capture_records + 1}) {
        bool failed = false;
        try { TraceBuffer<Record> invalid(cap); } catch (const std::invalid_argument&) { failed = true; }
        check(failed, "invalid capacity");
    }
    std::uint64_t result = 123;
    check(qpcOffsetUs(100, 100, 3, 0, result) && result == 0, "origin");
    check(!qpcOffsetUs(99, 100, 3, 1, result), "before origin");
    check(!qpcOffsetUs(101, 100, 0, 1, result), "zero frequency");
    check(!qpcOffsetUs(101, 100, 1000000001ULL, 1, result), "frequency bound");
    check(!qpcOffsetUs(101, 100, 3, max_capture_us + 1, result), "duration bound");
    check(qpcOffsetUs(101, 100, 3, 333334, result) && result == 333333, "floor conversion");
    check(!qpcOffsetUs(101, 100, 3, 333333, result) && result == 333333, "fractional boundary");
    check(qpcOffsetUs(103, 100, 3, 1000000, result) && result == 1000000, "exact boundary");
    check(!qpcOffsetUs(104, 100, 3, 1000000, result), "outside capture");
    check(!qpcOffsetUs(UINT64_MAX, 0, 1, max_capture_us, result), "huge delta");
    check(qpcOffsetUs(UINT64_MAX, UINT64_MAX - 1000, 1000000000ULL, 1, result) && result == 1, "large origin");
    check(qpcOffsetUs(3600000000000ULL, 0, 1000000000ULL, max_capture_us, result) && result == max_capture_us, "maximum duration");
    std::uint32_t seed = 0x4e8ac1u;
    const auto next = [&]() { seed = seed * 1664525u + 1013904223u; return seed; };
    for (unsigned i = 0; i < 20000; ++i) {
        const std::uint64_t frequency = 1u + next() % 1000000000u;
        const std::uint64_t ticks = next();
        const std::uint64_t duration = next() % (max_capture_us + 1);
        // Independent rational oracle: ticks <= 2^32-1, so multiplication is safe.
        const std::uint64_t numerator = ticks * 1000000ULL;
        const bool valid = numerator <= duration * frequency;
        result = UINT64_MAX;
        const bool actual = qpcOffsetUs(ticks + 42, 42, frequency, duration, result);
        check(actual == valid, "rational acceptance oracle");
        check(actual ? result == numerator / frequency : result == UINT64_MAX, "rational result oracle");
    }
    std::cout << checks << " trace buffer and clock assertions passed\n";
}
