#include "process-payload.h"
#include <iostream>
#include <stdexcept>
#include <string>
#include <vector>
using namespace shell_doctor;
int main(){
    unsigned checks=0;
    auto check=[&](bool ok,const char* msg){if(!ok)throw std::runtime_error(msg);++checks;};
    for(unsigned width:{4u,8u}) for(unsigned sidCount:{0u,1u,15u,16u}){
        ProcessEventSchema s{0x3d6fa8d0,0xfe05,0x11d0,{0x9d,0xda,0x00,0xc0,0x4f,0xd7,0xba,0x7c},
            2,1,true,width==4,width==8,false,false};
        std::vector<std::uint8_t> data(width+16u,0);
        data[0]=1;data[width]=42;
        const auto sidOffset=data.size();
        if(sidCount==16){data.resize(data.size()+4,0);} // absent SID
        else{
            data.resize(data.size()+2*width,0);data[sidOffset]=1;
            const auto sid=data.size();data.resize(sid+8+4*sidCount,0);
            data[sid]=1;data[sid+1]=static_cast<std::uint8_t>(sidCount);
        }
        const auto nameOffset=data.size();
        for(char ch:std::string("C:\\private\\EXPLORER.EXE"))data.push_back(static_cast<std::uint8_t>(ch));
        data.push_back(0);
        data.insert(data.end(),{0x41,0,0,0});
        ProcessObservation out{};
        check(decodeProcessPayload(s,data.data(),data.size(),out)==ProcessPrefixResult::ok,"complete process payload");
        check(out.identity.pid==42 && out.identity.objectKey==1 && out.start && out.explorerBasename,"classification");
        auto reject=[&](const std::vector<std::uint8_t>& v,std::size_t n){
            check(decodeProcessPayload(s,v.data(),n,out)==ProcessPrefixResult::malformed,"malformed payload");
            check(out.identity.pid==42 && out.identity.objectKey==1 && out.start && out.explorerBasename,"failure preserves output");
        };
        for(std::size_t n=0;n<data.size();++n)reject(data,n);
        auto bad=data;bad.push_back(0);reject(bad,bad.size());
        bad=data;bad.push_back(0);bad.push_back(0);reject(bad,bad.size());
        bad=data;bad.back()=1;reject(bad,bad.size());
        if(sidCount!=16){
            bad=data;bad[sidOffset+2*width]=2;reject(bad,bad.size());
            bad=data;bad[sidOffset+2*width+1]=16;reject(bad,bad.size());
        }
        // Non-Explorer lifetimes must survive to delimit PID reuse, without
        // exporting arbitrary image names or command lines.
        bad=data;bad[nameOffset+11]='N';
        check(decodeProcessPayload(s,bad.data(),bad.size(),out)==ProcessPrefixResult::ok && !out.explorerBasename,"other process retained");
        s.opcode=2;
        check(decodeProcessPayload(s,data.data(),data.size(),out)==ProcessPrefixResult::ok && !out.start && out.explorerBasename,"stop classification");
    }
    std::cout<<checks<<" process payload assertions passed\n";
}
