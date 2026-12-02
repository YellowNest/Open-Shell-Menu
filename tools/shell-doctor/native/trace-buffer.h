#pragma once
#include <cstddef>
#include <cstdint>
#include <limits>
#include <memory>
#include <stdexcept>
#include <type_traits>

namespace shell_doctor {
constexpr std::uint64_t max_capture_us = 3600000000ULL;
constexpr std::size_t max_capture_records = 10000;

// One ProcessTrace callback thread writes; inspect only after that thread joins.
// Storage is allocated once, before the callback starts. No allocation or
// exception is permitted on the append path. Capacity loss is explicit.
template<class Record>
class TraceBuffer final {
    static_assert(std::is_trivially_copyable_v<Record>);
    static_assert(std::is_nothrow_copy_assignable_v<Record>);
public:
    explicit TraceBuffer(std::size_t capacity)
        : capacity_(validate(capacity)), records_(std::make_unique<Record[]>(capacity_)) {}
    TraceBuffer(const TraceBuffer&) = delete;
    TraceBuffer& operator=(const TraceBuffer&) = delete;
    TraceBuffer(TraceBuffer&&) = delete;
    TraceBuffer& operator=(TraceBuffer&&) = delete;
    bool append(const Record& record) noexcept {
        if (size_ == capacity_) {
            if (dropped_ != std::numeric_limits<std::uint64_t>::max()) ++dropped_;
            return false;
        }
        records_[size_++] = record;
        return true;
    }
    const Record* data() const noexcept { return records_.get(); }
    std::size_t size() const noexcept { return size_; }
    std::uint64_t dropped() const noexcept { return dropped_; }
private:
    static std::size_t validate(std::size_t capacity) {
        if (capacity == 0 || capacity > max_capture_records)
            throw std::invalid_argument("invalid trace buffer capacity");
        return capacity;
    }
    const std::size_t capacity_;
    std::unique_ptr<Record[]> records_;
    std::size_t size_ = 0;
    std::uint64_t dropped_ = 0;
};

// Convert raw QPC ticks from a single capture to integer microseconds.
// Require the same clock/frequency for all input; reject pre-origin and
// out-of-window timestamps, including fractional ticks beyond the boundary.
// Conservative frequency bound makes the remainder multiplication safe.
inline bool qpcOffsetUs(std::uint64_t timestamp, std::uint64_t origin,
                        std::uint64_t frequency, std::uint64_t durationUs,
                        std::uint64_t& result) noexcept {
    if (frequency == 0 || frequency > 1000000000ULL ||
        durationUs > max_capture_us || timestamp < origin) return false;
    const auto delta = timestamp - origin;
    const auto seconds = delta / frequency;
    if (seconds > durationUs / 1000000ULL) return false;
    const auto product = (delta % frequency) * 1000000ULL;
    const auto whole = seconds * 1000000ULL + product / frequency;
    if (whole > durationUs || (whole == durationUs && product % frequency != 0))
        return false;
    result = whole;
    return true;
}
}
