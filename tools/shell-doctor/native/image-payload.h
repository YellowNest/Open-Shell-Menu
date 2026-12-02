#pragma once
#include <array>
#include <cstddef>
#include <cstdint>

namespace shell_doctor {
// Payload only: caller must verify classic Image_Load schema and pointer width.
// https://learn.microsoft.com/en-us/windows/win32/etw/image-load
enum class ImageDecode { ok, excluded, unsupported, malformed };
struct ImageObservation {
    std::uint32_t pid = 0;
    std::array<char,129> basename{};
};
inline ImageDecode decodeImageLoad(unsigned opcode, unsigned pointerBytes,
    const std::uint8_t* data, std::size_t size, ImageObservation& out) noexcept {
    if (opcode == 2 || opcode == 3 || opcode == 4) return ImageDecode::excluded;
    if (opcode != 10 || (pointerBytes != 4 && pointerBytes != 8))
        return ImageDecode::unsupported;
    // Three pointer-qualified fields and eight uint32 fields precede FileName.
    const std::size_t prefix = 3u * pointerBytes + 32u;
    if (!data || size < prefix + 2 || (size-prefix)%2 != 0 || size > 65535)
        return ImageDecode::malformed;
    ImageObservation result{};
    for (unsigned i=0;i<4;++i)
        result.pid |= static_cast<std::uint32_t>(data[2u*pointerBytes+i]) << (8u*i);
    if (!result.pid) return ImageDecode::malformed;
    std::size_t begin=prefix, end=prefix;
    bool terminated=false;
    for (std::size_t i=prefix;i<size;i+=2) {
        const unsigned ch=static_cast<unsigned>(data[i]) | (static_cast<unsigned>(data[i+1])<<8);
        if (!ch) { end=i; terminated=true; break; }
        if (ch=='/' || ch=='\\') begin=i+2;
    }
    if (!terminated || end+2!=size || end<=begin || (end-begin)/2>128)
        return ImageDecode::malformed;
    std::size_t n=0;
    for (std::size_t i=begin;i<end;i+=2) {
        unsigned ch=static_cast<unsigned>(data[i]) | (static_cast<unsigned>(data[i+1])<<8);
        if (ch>='A' && ch<='Z') ch+=32;
        const bool alnum=(ch>='a'&&ch<='z')||(ch>='0'&&ch<='9');
        if (!alnum && (n==0 || !(ch==' '||ch=='.'||ch=='_'||ch=='+'||ch=='('||ch==')'||ch=='-')))
            return ImageDecode::malformed;
        result.basename[n++]=static_cast<char>(ch);
    }
    out=result;
    return ImageDecode::ok;
}
}
