#pragma once
#include "capture-buffer.h"
#include <windows.h>
#include <evntcons.h>

namespace shell_doctor {
// Only the two documented classic providers are relevant. Other providers
// (including ETW metadata) are ignored. Unsupported relevant layouts are
// passed to the strict decoders and mark the capture incomplete.
inline void WINAPI collectRecord(PEVENT_RECORD record) noexcept {
    if(!record || !record->UserContext)return;
    auto& buffer=*static_cast<CaptureBuffer*>(record->UserContext);
    const auto& h=record->EventHeader;
    const auto& g=h.ProviderId;
    const std::array<std::uint8_t,8> tail{g.Data4[0],g.Data4[1],g.Data4[2],g.Data4[3],g.Data4[4],g.Data4[5],g.Data4[6],g.Data4[7]};
    const auto flags=h.Flags;
    const auto ticks=static_cast<std::uint64_t>(h.TimeStamp.QuadPart);
    const auto* data=static_cast<const std::uint8_t*>(record->UserData);
    const bool classic=(flags&EVENT_HEADER_FLAG_CLASSIC_HEADER)!=0;
    const bool h32=(flags&EVENT_HEADER_FLAG_32_BIT_HEADER)!=0;
    const bool h64=(flags&EVENT_HEADER_FLAG_64_BIT_HEADER)!=0;
    const bool stringOnly=(flags&EVENT_HEADER_FLAG_STRING_ONLY)!=0;
    const bool traceMessage=(flags&EVENT_HEADER_FLAG_TRACE_MESSAGE)!=0;
    if(g.Data1==0x3d6fa8d0 && g.Data2==0xfe05 && g.Data3==0x11d0 &&
       tail==std::array<std::uint8_t,8>{0x9d,0xda,0,0xc0,0x4f,0xd7,0xba,0x7c}){
        buffer.process({g.Data1,g.Data2,g.Data3,tail,h.EventDescriptor.Version,h.EventDescriptor.Opcode,
                        classic,h32,h64,stringOnly,traceMessage},data,record->UserDataLength,ticks);
    }else if(g.Data1==0x2cb15d1d && g.Data2==0x5fc1 && g.Data3==0x11d2 &&
       tail==std::array<std::uint8_t,8>{0xab,0xe1,0,0xa0,0xc9,0x11,0xf5,0x18}){
        buffer.image({g.Data1,g.Data2,g.Data3,tail,h.EventDescriptor.Version,h.EventDescriptor.Opcode,
                      classic,h32,h64,stringOnly,traceMessage},data,record->UserDataLength,ticks);
    }
}
}
