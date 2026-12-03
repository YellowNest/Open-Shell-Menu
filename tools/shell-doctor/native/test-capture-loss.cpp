#include "capture-loss.h"
#include <iostream>
#include <limits>
int main() {
    unsigned checks=0;
    for (bool completed : {false,true})
    for (int events=-1;events<=1;++events)
    for (int buffers=-1;buffers<=1;++buffers)
    for (unsigned rejected : {0u,1u})
    for (unsigned dropped : {0u,1u}) {
        const auto count=[](int n)->std::optional<std::uint64_t>{
            if(n<0)return std::nullopt;
            return static_cast<std::uint64_t>(n);
        };
        const auto result=shell_doctor::summarizeLoss(completed,count(events),count(buffers),rejected,dropped);
        const bool known=completed&&events>=0&&buffers>=0;
        if(result.lostEvents.has_value()!=known ||
           (known&&*result.lostEvents!=static_cast<std::uint64_t>(events)) ||
           result.truncated!=(!known||events!=0||buffers!=0||rejected!=0||dropped!=0))return 1;
        ++checks;
    }
    const auto max=(std::numeric_limits<std::uint64_t>::max)();
    const auto large=shell_doctor::summarizeLoss(true,max,max,max,max);
    if(!large.lostEvents||*large.lostEvents!=max||!large.truncated)return 1;
    std::cout<<checks+1<<" final capture loss assertions passed\n";
}
