#include "process-prefix.h"
#include <iostream>
#include <stdexcept>
#include <vector>
using namespace shell_doctor;
int main() {
    unsigned checks=0;
    auto check=[&](bool ok,const char* msg){if(!ok)throw std::runtime_error(msg);++checks;};
    for(unsigned width:{4u,8u}) {
        ProcessEventSchema s{0x3d6fa8d0,0xfe05,0x11d0,{0x9d,0xda,0x00,0xc0,0x4f,0xd7,0xba,0x7c},
            2,1,true,width==4,width==8,false,false};
        std::vector<std::uint8_t> data(width+16u,0);
        data[0]=0x78;data[1]=0x56;data[2]=0x34;data[3]=0x12;
        if(width==8)data[7]=0xab;
        data[width]=0x21;data[width+1]=0x43;
        ProcessPrefix out{};
        const std::uint64_t key=width==4?0x12345678ULL:0xab00000012345678ULL;
        for(unsigned opcode:{1u,2u}) {
            s.opcode=opcode;
            check(decodeProcessPrefix(s,data.data(),data.size(),out)==ProcessPrefixResult::ok,"prefix decoded");
            check(out.pid==0x4321 && out.objectKey==key,"target PID and pointer width");
        }
        auto reject=[&](const ProcessEventSchema& schema,const std::uint8_t* p,std::size_t n,ProcessPrefixResult expected){
            check(decodeProcessPrefix(schema,p,n,out)==expected,"rejection classification");
            check(out.pid==0x4321 && out.objectKey==key,"failure leaves output unchanged");
        };
        for(std::size_t n=0;n<data.size();++n)reject(s,data.data(),n,ProcessPrefixResult::malformed);
        reject(s,nullptr,data.size(),ProcessPrefixResult::malformed);
        reject(s,data.data(),65536,ProcessPrefixResult::malformed);
        for(unsigned opcode:{3u,4u,39u,32u}) {
            auto bad=s;bad.opcode=opcode;
            reject(bad,data.data(),data.size(),opcode==32?ProcessPrefixResult::unsupported:ProcessPrefixResult::excluded);
        }
        auto bad=s;bad.version=3;reject(bad,data.data(),data.size(),ProcessPrefixResult::unsupported);
        bad=s;bad.data4[7]^=1;reject(bad,data.data(),data.size(),ProcessPrefixResult::unsupported);
        bad=s;bad.classic=false;reject(bad,data.data(),data.size(),ProcessPrefixResult::unsupported);
        bad=s;bad.header32=bad.header64=true;reject(bad,data.data(),data.size(),ProcessPrefixResult::unsupported);
        bad=s;bad.header32=bad.header64=false;reject(bad,data.data(),data.size(),ProcessPrefixResult::unsupported);
        bad=s;bad.stringOnly=true;reject(bad,data.data(),data.size(),ProcessPrefixResult::unsupported);
        bad=s;bad.traceMessage=true;reject(bad,data.data(),data.size(),ProcessPrefixResult::unsupported);
        auto zero=data;zero[width]=zero[width+1]=0;
        reject(s,zero.data(),zero.size(),ProcessPrefixResult::malformed);
        zero=data;for(unsigned i=0;i<width;++i)zero[i]=0;
        reject(s,zero.data(),zero.size(),ProcessPrefixResult::malformed);
    }
    std::cout<<checks<<" process prefix assertions passed\n";
}
