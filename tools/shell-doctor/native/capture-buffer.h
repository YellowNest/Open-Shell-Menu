#pragma once
#include "trace-buffer.h"
#include "process-payload.h"
#include "image-payload.h"

namespace shell_doctor {
enum class CaptureKind { processStart, processStop, imageLoad };
struct CaptureRecord {
    CaptureKind kind{};
    std::uint64_t offsetUs=0, objectKey=0; // internal only
    std::uint32_t pid=0;
    bool explorer=false;
    std::array<char,129> module{};
};
// Single callback writer. Inspect only after joining the consumer.
// Rejected relevant events make the capture incomplete, never silently clean.
class CaptureBuffer {
public:
    CaptureBuffer(std::size_t capacity,std::uint64_t origin,std::uint64_t frequency,std::uint64_t duration)
        : records_(capacity),origin_(origin),frequency_(frequency),duration_(duration) {
        std::uint64_t zero=0;
        if(!qpcOffsetUs(origin,origin,frequency,duration,zero))
            throw std::invalid_argument("invalid capture clock");
    }
    void process(const ProcessEventSchema& schema,const std::uint8_t* data,std::size_t size,std::uint64_t ticks) noexcept {
        ProcessObservation obs{};
        const auto status=decodeProcessPayload(schema,data,size,obs);
        if(status==ProcessPrefixResult::excluded)return;
        if(status!=ProcessPrefixResult::ok){reject();return;}
        CaptureRecord rec{};
        rec.kind=obs.start?CaptureKind::processStart:CaptureKind::processStop;
        rec.pid=obs.identity.pid;rec.objectKey=obs.identity.objectKey;rec.explorer=obs.explorerBasename;
        append(rec,ticks);
    }
    void image(const ImageEventSchema& schema,const std::uint8_t* data,std::size_t size,std::uint64_t ticks) noexcept {
        ImageObservation obs{};
        const auto status=decodeImageEvent(schema,data,size,obs);
        if(status==ImageDecode::excluded)return;
        if(status!=ImageDecode::ok){reject();return;}
        CaptureRecord rec{};
        rec.kind=CaptureKind::imageLoad;rec.pid=obs.pid;rec.module=obs.basename;
        append(rec,ticks);
    }
    const TraceBuffer<CaptureRecord>& records() const noexcept{return records_;}
    std::uint64_t rejected() const noexcept{return rejected_;}
    bool incomplete() const noexcept{return rejected_!=0||records_.dropped()!=0;}
private:
    void reject() noexcept {
        if(rejected_!=(std::numeric_limits<std::uint64_t>::max)())++rejected_;
    }
    void append(CaptureRecord& rec,std::uint64_t ticks) noexcept {
        if(!qpcOffsetUs(ticks,origin_,frequency_,duration_,rec.offsetUs)){reject();return;}
        records_.append(rec);
    }
    TraceBuffer<CaptureRecord> records_;
    const std::uint64_t origin_,frequency_,duration_;
    std::uint64_t rejected_=0;
};
}
