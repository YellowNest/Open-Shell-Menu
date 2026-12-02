#pragma once
#include <array>
#include <cstddef>
#include <cstdint>

namespace shell_doctor {
// Prefix only, not a complete event decoder. The variable SID and string
// fields must be validated independently before accepting a lifecycle event.
// https://learn.microsoft.com/en-us/windows/win32/etw/process-v2-typegroup1
struct ProcessEventSchema {
    std::uint32_t data1;
    std::uint16_t data2, data3;
    std::array<std::uint8_t,8> data4;
    unsigned version, opcode;
    bool classic, header32, header64, stringOnly, traceMessage;
};
enum class ProcessPrefixResult { ok, excluded, unsupported, malformed };
struct ProcessPrefix {
    // Kernel object address: internal matching only, never serialize.
    // It may be reused and is not a permanent process-instance identifier.
    std::uint64_t objectKey = 0;
    std::uint32_t pid = 0;
};
inline ProcessPrefixResult decodeProcessPrefix(const ProcessEventSchema& s,
    const std::uint8_t* data, std::size_t size, ProcessPrefix& out) noexcept {
    if (s.data1 != 0x3d6fa8d0 || s.data2 != 0xfe05 || s.data3 != 0x11d0 ||
        s.data4 != std::array<std::uint8_t,8>{0x9d,0xda,0x00,0xc0,0x4f,0xd7,0xba,0x7c} ||
        s.version != 2 || !s.classic || s.header32 == s.header64 ||
        s.stringOnly || s.traceMessage) return ProcessPrefixResult::unsupported;
    if (s.opcode == 3 || s.opcode == 4 || s.opcode == 39) return ProcessPrefixResult::excluded;
    if (s.opcode != 1 && s.opcode != 2) return ProcessPrefixResult::unsupported;
    const unsigned width = s.header32 ? 4u : 8u;
    // Pointer, PID, parent PID, session ID, exit status; SID follows.
    if (!data || size < width + 16u || size > 65535) return ProcessPrefixResult::malformed;
    ProcessPrefix result{};
    for (unsigned i=0;i<width;++i)
        result.objectKey |= static_cast<std::uint64_t>(data[i]) << (8u*i);
    for (unsigned i=0;i<4;++i)
        result.pid |= static_cast<std::uint32_t>(data[width+i]) << (8u*i);
    if (!result.pid || !result.objectKey) return ProcessPrefixResult::malformed;
    out = result;
    return ProcessPrefixResult::ok;
}
}
