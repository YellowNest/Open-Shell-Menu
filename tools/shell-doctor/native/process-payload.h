#pragma once
#include "process-prefix.h"

namespace shell_doctor {
// Strict classic v2 payload validation. No SID, command line or path retained.
// MOF Sid extension: absent = four zero bytes; present = TOKEN_USER followed
// by a SID with 8-byte header and four bytes per subauthority.
// https://learn.microsoft.com/en-us/windows/win32/etw/event-tracing-mof-qualifiers
// https://learn.microsoft.com/en-us/windows/win32/etw/retrieving-event-data-using-mof
struct ProcessObservation {
    ProcessPrefix identity{}; // internal only; not a serializable instance ID
    bool start = false;
    bool explorerBasename = false; // basename match, not executable authenticity
};
inline ProcessPrefixResult decodeProcessPayload(const ProcessEventSchema& s,
    const std::uint8_t* data, std::size_t size, ProcessObservation& out) noexcept {
    ProcessObservation result{};
    const auto status=decodeProcessPrefix(s,data,size,result.identity);
    if(status!=ProcessPrefixResult::ok) return status;
    const std::size_t width=s.header32?4u:8u;
    std::size_t pos=width+16u;
    if(size-pos<4) return ProcessPrefixResult::malformed;
    const bool present=data[pos]||data[pos+1]||data[pos+2]||data[pos+3];
    if(present){
        if(size-pos<2*width+8) return ProcessPrefixResult::malformed;
        pos+=2*width;
        if(data[pos]!=1 || data[pos+1]>15) return ProcessPrefixResult::malformed;
        const std::size_t sidSize=8u+4u*data[pos+1];
        if(size-pos<sidSize) return ProcessPrefixResult::malformed;
        pos+=sidSize;
    }else pos+=4;
    std::size_t base=pos;
    while(pos<size && data[pos]){
        if(data[pos]=='/'||data[pos]=='\\') base=pos+1;
        ++pos;
    }
    if(pos==size || pos==base) return ProcessPrefixResult::malformed;
    constexpr char explorer[]="explorer.exe";
    result.explorerBasename=pos-base==sizeof(explorer)-1;
    for(std::size_t i=0;result.explorerBasename && i<sizeof(explorer)-1;++i){
        unsigned ch=data[base+i];
        if(ch>='A'&&ch<='Z')ch+=32;
        if(ch!=static_cast<unsigned>(explorer[i]))result.explorerBasename=false;
    }
    ++pos; // ANSI terminator; UTF-16 command line may be unaligned.
    if(size-pos<2 || (size-pos)%2!=0) return ProcessPrefixResult::malformed;
    while(size-pos>=2){
        if(data[pos]==0 && data[pos+1]==0){
            if(size-pos!=2) return ProcessPrefixResult::malformed;
            result.start=s.opcode==1;
            out=result;
            return ProcessPrefixResult::ok;
        }
        pos+=2;
    }
    return ProcessPrefixResult::malformed;
}
}
