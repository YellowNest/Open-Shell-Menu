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
