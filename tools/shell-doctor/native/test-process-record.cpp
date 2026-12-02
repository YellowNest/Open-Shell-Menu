#include "process-record.h"
#include <evntrace.h>
#include <tdh.h>
#include <cstring>
#include <iostream>
#include <limits>
#include <stdexcept>
#include <string>
#include <vector>
using namespace shell_doctor;

namespace {
std::vector<BYTE> property(EVENT_RECORD& rec,const wchar_t* name) {
    PROPERTY_DATA_DESCRIPTOR descriptor{};
    descriptor.PropertyName=static_cast<ULONGLONG>(reinterpret_cast<ULONG_PTR>(name));
    descriptor.ArrayIndex=(std::numeric_limits<ULONG>::max)();
    ULONG size=0;
    auto status=TdhGetPropertySize(&rec,0,nullptr,1,&descriptor,&size);
    if(status!=ERROR_SUCCESS)throw std::runtime_error("TDH size: "+std::to_string(status));
    if(!size||size>rec.UserDataLength)throw std::runtime_error("TDH property exceeds payload");
    std::vector<BYTE> bytes(size);
    status=TdhGetProperty(&rec,0,nullptr,1,&descriptor,size,bytes.data());
    if(status!=ERROR_SUCCESS)throw std::runtime_error("TDH property: "+std::to_string(status));
    return bytes;
}
}
int main(){
    unsigned checks=0;
    auto check=[&](bool ok,const char* msg){if(!ok)throw std::runtime_error(msg);++checks;};
    for(unsigned width:{4u,8u}) for(bool sidPresent:{false,true}){
        std::vector<std::uint8_t> data(width+16u,0);
        data[0]=0x78;data[1]=0x56;
        if(width==8)data[7]=0xab;
        data[width]=0x34;data[width+1]=0x12;
        if(sidPresent){
            const auto token=data.size();
            data.resize(token+2*width,0);
            data[token]=1;
            // SID S-1-5-18; synthetic only.
            data.insert(data.end(),{1,1,0,0,0,0,0,5,18,0,0,0});
        }else data.insert(data.end(),{0,0,0,0});
        constexpr char image[]="EXPLORER.EXE";
        data.insert(data.end(),image,image+sizeof(image));
        data.insert(data.end(),{0x41,0,0,0});
        EVENT_RECORD rec{};
        rec.EventHeader.ProviderId={0x3d6fa8d0,0xfe05,0x11d0,{0x9d,0xda,0x00,0xc0,0x4f,0xd7,0xba,0x7c}};
        rec.EventHeader.EventDescriptor.Version=2;
        rec.EventHeader.EventDescriptor.Opcode=1;
        rec.EventHeader.ProcessId=999;
        rec.EventHeader.Flags=static_cast<USHORT>(EVENT_HEADER_FLAG_CLASSIC_HEADER |
            (width==4?EVENT_HEADER_FLAG_32_BIT_HEADER:EVENT_HEADER_FLAG_64_BIT_HEADER));
        rec.UserData=data.data();
        rec.UserDataLength=static_cast<USHORT>(data.size());
        ProcessObservation out{};
        const std::uint64_t key=width==4?0x5678ULL:0xab00000000005678ULL;
        check(decodeProcessRecord(rec,out)==ProcessPrefixResult::ok,"process record accepted");
        check(out.identity.pid==0x1234 && out.identity.objectKey==key && out.start && out.explorerBasename,"payload identity");
        const auto pidBytes=property(rec,L"ProcessId");
        check(pidBytes.size()==sizeof(std::uint32_t),"TDH PID width");
        std::uint32_t pid=0;
        std::memcpy(&pid,pidBytes.data(),sizeof(pid));
        check(pid==out.identity.pid,"TDH PID agreement");
        const auto imageBytes=property(rec,L"ImageFileName");
        check(imageBytes.size()==sizeof(image),"TDH ANSI image size");
        check(std::memcmp(imageBytes.data(),image,sizeof(image))==0,"TDH image agreement");
        auto reject=[&](const EVENT_RECORD& bad,ProcessPrefixResult expected){
            check(decodeProcessRecord(bad,out)==expected,"rejected process record");
            check(out.identity.pid==0x1234 && out.identity.objectKey==key && out.start && out.explorerBasename,"output unchanged");
        };
        auto bad=rec;bad.EventHeader.Flags=0;reject(bad,ProcessPrefixResult::unsupported);
        bad=rec;bad.EventHeader.Flags|=EVENT_HEADER_FLAG_32_BIT_HEADER|EVENT_HEADER_FLAG_64_BIT_HEADER;reject(bad,ProcessPrefixResult::unsupported);
        bad=rec;bad.EventHeader.Flags|=EVENT_HEADER_FLAG_STRING_ONLY;reject(bad,ProcessPrefixResult::unsupported);
        bad=rec;bad.EventHeader.Flags|=EVENT_HEADER_FLAG_TRACE_MESSAGE;reject(bad,ProcessPrefixResult::unsupported);
        bad=rec;bad.EventHeader.ProviderId.Data1^=1;reject(bad,ProcessPrefixResult::unsupported);
        bad=rec;bad.EventHeader.EventDescriptor.Version=3;reject(bad,ProcessPrefixResult::unsupported);
        bad=rec;bad.EventHeader.EventDescriptor.Opcode=3;reject(bad,ProcessPrefixResult::excluded);
        bad=rec;bad.UserData=nullptr;reject(bad,ProcessPrefixResult::malformed);
        bad=rec;--bad.UserDataLength;reject(bad,ProcessPrefixResult::malformed);
        rec.EventHeader.EventDescriptor.Opcode=2;
        check(decodeProcessRecord(rec,out)==ProcessPrefixResult::ok && !out.start && out.identity.objectKey==key,"stop identity");
    }
    std::cout<<checks<<" Windows process record and TDH assertions passed\n";
}
