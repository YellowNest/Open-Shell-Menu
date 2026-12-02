#include "image-record.h"
#include <evntrace.h>
#include <tdh.h>
#include <cstring>
#include <limits>
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>
using namespace shell_doctor;
namespace {
// Independent OS decoder, only for known synthetic test records.
// Bound allocations and never log the property content.
std::vector<BYTE> tdhProperty(EVENT_RECORD& rec,const wchar_t* name) {
    PROPERTY_DATA_DESCRIPTOR descriptor{};
    descriptor.PropertyName=static_cast<ULONGLONG>(reinterpret_cast<ULONG_PTR>(name));
    descriptor.ArrayIndex=(std::numeric_limits<ULONG>::max)();
    ULONG size=0;
    auto status=TdhGetPropertySize(&rec,0,nullptr,1,&descriptor,&size);
    if(status!=ERROR_SUCCESS)
        throw std::runtime_error("TdhGetPropertySize failed: "+std::to_string(status));
    if(size==0||size>rec.UserDataLength)
        throw std::runtime_error("TDH property size outside payload");
    std::vector<BYTE> bytes(size);
    status=TdhGetProperty(&rec,0,nullptr,1,&descriptor,size,bytes.data());
    if(status!=ERROR_SUCCESS)
        throw std::runtime_error("TdhGetProperty failed: "+std::to_string(status));
    return bytes;
}
}
int main() {
    unsigned checks=0;
    auto check=[&](bool ok,const char* msg){if(!ok)throw std::runtime_error(msg);++checks;};
    for(unsigned width:{4u,8u}) {
        std::vector<std::uint8_t> data(3u*width+32u,0);
        data[2u*width]=0x34;data[2u*width+1]=0x12;
        for(char ch:std::string("C:\\private\\EXAMPLE.DLL")){
            data.push_back(static_cast<std::uint8_t>(ch));data.push_back(0);
        }
        data.push_back(0);data.push_back(0);
        EVENT_RECORD rec{};
        rec.EventHeader.ProviderId={0x2cb15d1d,0x5fc1,0x11d2,{0xab,0xe1,0x00,0xa0,0xc9,0x11,0xf5,0x18}};
        rec.EventHeader.EventDescriptor.Version=2;
        rec.EventHeader.EventDescriptor.Opcode=10;
        rec.EventHeader.ProcessId=999;
        rec.EventHeader.Flags=static_cast<USHORT>(EVENT_HEADER_FLAG_CLASSIC_HEADER |
            (width==4?EVENT_HEADER_FLAG_32_BIT_HEADER:EVENT_HEADER_FLAG_64_BIT_HEADER));
        rec.UserData=data.data();
        rec.UserDataLength=static_cast<USHORT>(data.size());
        ImageObservation out{};
        check(decodeImageRecord(rec,out)==ImageDecode::ok,"EVENT_RECORD mapping");
        check(out.pid==0x1234 && std::string(out.basename.data())=="example.dll","payload PID not header PID");
        const auto pidBytes=tdhProperty(rec,L"ProcessId");
        check(pidBytes.size()==sizeof(std::uint32_t),"TDH target PID width");
        std::uint32_t tdhPid=0;
        std::memcpy(&tdhPid,pidBytes.data(),sizeof(tdhPid));
        check(tdhPid==out.pid,"TDH agrees with decoded payload PID");
        const auto nameBytes=tdhProperty(rec,L"FileName");
        const wchar_t expectedName[]=L"C:\\private\\EXAMPLE.DLL";
        check(nameBytes.size()==sizeof(expectedName),"TDH filename width");
        check(std::memcmp(nameBytes.data(),expectedName,sizeof(expectedName))==0,"TDH agrees with fixture filename");
        auto reject=[&](const EVENT_RECORD& r,ImageDecode expected){
            check(decodeImageRecord(r,out)==expected,"invalid record rejected");
            check(out.pid==0x1234 && std::string(out.basename.data())=="example.dll","output unchanged");
        };
        auto bad=rec;bad.EventHeader.Flags=0;reject(bad,ImageDecode::unsupported);
        bad=rec;bad.EventHeader.Flags|=EVENT_HEADER_FLAG_STRING_ONLY;reject(bad,ImageDecode::unsupported);
        bad=rec;bad.EventHeader.Flags|=EVENT_HEADER_FLAG_TRACE_MESSAGE;reject(bad,ImageDecode::unsupported);
        bad=rec;bad.EventHeader.Flags|=EVENT_HEADER_FLAG_32_BIT_HEADER|EVENT_HEADER_FLAG_64_BIT_HEADER;reject(bad,ImageDecode::unsupported);
        bad=rec;bad.EventHeader.ProviderId.Data1^=1;reject(bad,ImageDecode::unsupported);
        bad=rec;bad.EventHeader.EventDescriptor.Version=1;reject(bad,ImageDecode::unsupported);
        bad=rec;bad.EventHeader.EventDescriptor.Opcode=3;reject(bad,ImageDecode::excluded);
        bad=rec;bad.UserData=nullptr;reject(bad,ImageDecode::malformed);
        bad=rec;--bad.UserDataLength;reject(bad,ImageDecode::malformed);
    }
    std::cout<<checks<<" Windows EVENT_RECORD mapping assertions passed\n";
}
