#include "capture-buffer.h"
#include <iostream>
#include <vector>
#include <stdexcept>
using namespace shell_doctor;
int main(){
    unsigned checks=0;
    auto check=[&](bool ok){if(!ok)throw std::runtime_error("capture buffer invariant");++checks;};
    for(unsigned width:{4u,8u}){
        ProcessEventSchema p{0x3d6fa8d0,0xfe05,0x11d0,{0x9d,0xda,0,0xc0,0x4f,0xd7,0xba,0x7c},2,1,true,width==4,width==8,false,false};
        ImageEventSchema i{0x2cb15d1d,0x5fc1,0x11d2,{0xab,0xe1,0,0xa0,0xc9,0x11,0xf5,0x18},2,10,true,width==4,width==8,false,false};
        std::vector<std::uint8_t> proc(width+20u,0),img(3u*width+32u,0);
        proc[0]=1;proc[width]=42;img[2u*width]=42;
        proc.insert(proc.end(),{'e','x','p','l','o','r','e','r','.','e','x','e',0,0,0});
        img.insert(img.end(),{'A',0,'.',0,'D',0,'L',0,'L',0,0,0});
        CaptureBuffer b(3,100,1000000,10);
        b.process(p,proc.data(),proc.size(),100);
        b.image(i,img.data(),img.size(),105);
        p.opcode=2;b.process(p,proc.data(),proc.size(),110);
        check(b.records().size()==3&&!b.incomplete());
        const auto* rec=b.records().data();
        check(rec[0].kind==CaptureKind::processStart&&rec[0].pid==42&&rec[0].objectKey==1&&rec[0].explorer);
        check(rec[1].kind==CaptureKind::imageLoad&&rec[1].offsetUs==5&&rec[1].objectKey==0&&rec[1].module[0]=='a');
        check(rec[2].kind==CaptureKind::processStop&&rec[2].offsetUs==10);
        b.image(i,img.data(),img.size(),105);
        check(b.records().dropped()==1&&b.incomplete());
        b.image(i,img.data(),img.size(),111);
        b.process(p,nullptr,0,105);
        b.image(i,img.data(),img.size()-1,105);
        check(b.rejected()==3&&b.records().size()==3);
        p.opcode=3;b.process(p,nullptr,0,105);
        i.opcode=4;b.image(i,nullptr,0,105);
        check(b.rejected()==3);
        i.version=3;b.image(i,nullptr,0,105);
        check(b.rejected()==4);
        CaptureBuffer c(1,100,1000000,10);
        p.opcode=1;c.process(p,proc.data(),proc.size(),99);
        check(c.incomplete()&&c.records().size()==0);
    }
    bool invalid=false;
    try{CaptureBuffer b(1,0,0,10);}catch(const std::invalid_argument&){invalid=true;}
    check(invalid);
    std::cout<<checks<<" mixed capture buffer assertions passed\n";
}
