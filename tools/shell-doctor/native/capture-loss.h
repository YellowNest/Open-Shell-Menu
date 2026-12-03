#pragma once
#include <cstdint>
#include <optional>

namespace shell_doctor {
// ETW buffer loss is not an event count. Never add it to EventsLost.
// Only a successful final stop and completed consumer establish a clean capture.
struct CaptureLoss {
    std::optional<std::uint64_t> lostEvents;
    bool truncated;
};
inline CaptureLoss summarizeLoss(bool consumerCompleted,
    std::optional<std::uint64_t> finalEventsLost,
    std::optional<std::uint64_t> finalRealtimeBuffersLost,
    std::uint64_t rejected, std::uint64_t dropped) noexcept {
    if (!consumerCompleted || !finalEventsLost || !finalRealtimeBuffersLost)
        return {std::nullopt,true};
    return {finalEventsLost, *finalRealtimeBuffersLost != 0 ||
        *finalEventsLost != 0 || rejected != 0 || dropped != 0};
}
}
