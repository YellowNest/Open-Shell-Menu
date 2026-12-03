#include "capture-record.h"
#include <iostream>
#include <stdexcept>
#include <vector>
using namespace shell_doctor;
int main(){
    unsigned checks=0;
    auto check=[&](bool ok){if(!ok)throw std::runtime_error("callback capture invariant");++checks;};
    for(unsigned width:{4u,8u}){
        CaptureBuffer b(3,100,1000000,10);
        std::vector<std::uint8_t> proc(width+20u,0),img(3u*width+32u,0);
        proc[0]=1;proc[width]=42;img[2u*width]=42;
        proc.insert(proc.end(),{'e','x','p','l','o','r','e','r','.','e','x','e',0,0,0});
        img.insert(img.end(),{'A',0,'.',0,'D',0,'L',0,'L',0,0,0});
        EVENT_RECORD rec{};
        rec.UserContext=&b;
        rec.EventHeader.ProcessId=999;
        rec.EventHeader.Flags=static_cast<USHORT>(EVENT_HEADER_FLAG_CLASSIC_HEADER |
            (width==4?EVENT_HEADER_FLAG_32_BIT_HEADER:EVENT_HEADER_FLAG_64_BIT_HEADER));
        rec.EventHeader.EventDescriptor.Version=2;
        rec.EventHeader.EventDescriptor.Opcode=1;
        rec.EventHeader.TimeStamp.QuadPart=100;
        rec.EventHeader.ProviderId={0x3d6fa8d0,0xfe05,0x11d0,{0x9d,0xda,0,0xc0,0x4f,0xd7,0xba,0x7c}};
        rec.UserData=proc.data();rec.UserDataLength=static_cast<USHORT>(proc.size());
        collectRecord(nullptr);
        auto bad=rec;bad.UserContext=nullptr;collectRecord(&bad);
        bad=rec;bad.EventHeader.ProviderId.Data4[7]^=1;collectRecord(&bad);
        check(b.records().size()==0&&!b.incomplete());
        collectRecord(&rec);
        auto image=rec;
        image.EventHeader.ProviderId={0x2cb15d1d,0x5fc1,0x11d2,{0xab,0xe1,0,0xa0,0xc9,0x11,0xf5,0x18}};
        image.EventHeader.EventDescriptor.Opcode=10;
        image.EventHeader.TimeStamp.QuadPart=105;
        image.UserData=img.data();image.UserDataLength=static_cast<USHORT>(img.size());
        collectRecord(&image);
        rec.EventHeader.EventDescriptor.Opcode=2;
        rec.EventHeader.TimeStamp.QuadPart=110;
        collectRecord(&rec);
        check(b.records().size()==3&&!b.incomplete());
        const auto* items=b.records().data();
        check(items[0].kind==CaptureKind::processStart&&items[0].pid==42&&items[0].explorer);
        check(items[1].kind==CaptureKind::imageLoad&&items[1].pid==42&&items[1].offsetUs==5);
        check(items[2].kind==CaptureKind::processStop&&items[2].offsetUs==10);
        bad=image;bad.EventHeader.EventDescriptor.Opcode=4;collectRecord(&bad);
        check(!b.incomplete());
        bad=image;bad.EventHeader.TimeStamp.QuadPart=-1;collectRecord(&bad);
        bad=rec;bad.EventHeader.EventDescriptor.Version=3;collectRecord(&bad);
        bad=image;bad.UserData=nullptr;collectRecord(&bad);
        check(b.rejected()==3&&b.incomplete());
        collectRecord(&image);
        check(b.records().dropped()==1&&b.records().size()==3);
    }
    std::cout<<checks<<" Windows capture callback assertions passed\n";
}
