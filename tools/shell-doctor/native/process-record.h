#pragma once
#include "process-payload.h"
#include <windows.h>
#include <evntcons.h>

namespace shell_doctor {
// Borrow the record only during the callback; identity comes from its payload.
inline ProcessPrefixResult decodeProcessRecord(const EVENT_RECORD& record, ProcessObservation& out) noexcept {
    const auto& h=record.EventHeader;
    const auto& g=h.ProviderId;
    const auto flags=h.Flags;
    const ProcessEventSchema schema{
        g.Data1,g.Data2,g.Data3,
        {g.Data4[0],g.Data4[1],g.Data4[2],g.Data4[3],g.Data4[4],g.Data4[5],g.Data4[6],g.Data4[7]},
        h.EventDescriptor.Version,h.EventDescriptor.Opcode,
        (flags & EVENT_HEADER_FLAG_CLASSIC_HEADER)!=0,
        (flags & EVENT_HEADER_FLAG_32_BIT_HEADER)!=0,
        (flags & EVENT_HEADER_FLAG_64_BIT_HEADER)!=0,
        (flags & EVENT_HEADER_FLAG_STRING_ONLY)!=0,
        (flags & EVENT_HEADER_FLAG_TRACE_MESSAGE)!=0
    };
    return decodeProcessPayload(schema,static_cast<const std::uint8_t*>(record.UserData),
                                record.UserDataLength,out);
}
}
