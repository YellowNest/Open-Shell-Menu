#include "image-payload.h"
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>
using namespace shell_doctor;
int main() {
    unsigned checks=0;
    auto check=[&](bool ok,const char* msg){if(!ok)throw std::runtime_error(msg);++checks;};
    for(unsigned width:{4u,8u}) {
        const std::size_t prefix=3u*width+32u;
        std::vector<std::uint8_t> data(prefix,0);
        data[2u*width]=0x34;data[2u*width+1]=0x12;
        for(char ch:std::string("C:\\private\\EXAMPLE.DLL")) {
            data.push_back(static_cast<std::uint8_t>(ch));data.push_back(0);
        }
        data.push_back(0);data.push_back(0);
        ImageObservation out{};
        check(decodeImageLoad(10,width,data.data(),data.size(),out)==ImageDecode::ok,"valid payload");
        check(out.pid==0x1234 && std::string(out.basename.data())=="example.dll","target PID and basename");
        const ImageEventSchema schema{0x2cb15d1d,0x5fc1,0x11d2,
            {0xab,0xe1,0x00,0xa0,0xc9,0x11,0xf5,0x18},2,10,true,width==4,width==8,false,false};
        check(decodeImageEvent(schema,data.data(),data.size(),out)==ImageDecode::ok,"verified schema");
        auto reject=[&](ImageEventSchema s){
            check(decodeImageEvent(s,data.data(),data.size(),out)==ImageDecode::unsupported,"reject incompatible schema");
            check(out.pid==0x1234 && std::string(out.basename.data())=="example.dll","schema rejection preserves output");
        };
        auto s=schema;s.data1^=1;reject(s);
        s=schema;s.data2^=1;reject(s);
        s=schema;s.data3^=1;reject(s);
        for(unsigned i=0;i<8;++i){s=schema;s.data4[i]^=1;reject(s);}
        for(unsigned v:{0u,1u,3u,255u}){s=schema;s.version=v;reject(s);}
        s=schema;s.classic=false;reject(s);
        s=schema;s.stringOnly=true;reject(s);
        s=schema;s.traceMessage=true;reject(s);
        s=schema;s.header32=s.header64=true;reject(s);
        s=schema;s.header32=s.header64=false;reject(s);
        s=schema;s.opcode=99;reject(s);
        s=schema;s.opcode=3;
        check(decodeImageEvent(s,data.data(),data.size(),out)==ImageDecode::excluded,"verified rundown excluded");
        for(std::size_t n=0;n<data.size();++n) {
            check(decodeImageLoad(10,width,data.data(),n,out)==ImageDecode::malformed,"truncated payload");
            check(out.pid==0x1234 && std::string(out.basename.data())=="example.dll","failure preserves output");
        }
        for(unsigned opcode:{2u,3u,4u})check(decodeImageLoad(opcode,width,data.data(),data.size(),out)==ImageDecode::excluded,"not load");
        check(decodeImageLoad(10,0,data.data(),data.size(),out)==ImageDecode::unsupported,"unknown width");
        check(decodeImageLoad(99,width,data.data(),data.size(),out)==ImageDecode::unsupported,"unknown opcode");
        check(decodeImageLoad(10,width,nullptr,data.size(),out)==ImageDecode::malformed,"null");
        data[2u*width]=0;data[2u*width+1]=0;
        check(decodeImageLoad(10,width,data.data(),data.size(),out)==ImageDecode::malformed,"zero PID");
    }
    std::cout<<checks<<" image payload assertions passed\n";
}
