// 系统自带 libIOReport.dylib 的函数声明。苹果没有公开这个库的头文件；
// 函数名和参数是公开资料里通行的写法（开源项目 macmon、Stats、asitop 都这样用），
// 这里只写了声明，没有抄任何项目的实现代码。
#ifndef CIOREPORT_H
#define CIOREPORT_H

#include <CoreFoundation/CoreFoundation.h>
#include <stdint.h>

CF_IMPLICIT_BRIDGING_ENABLED

typedef struct IOReportSubscription *IOReportSubscriptionRef;

CFMutableDictionaryRef IOReportCopyChannelsInGroup(CFStringRef group, CFStringRef subgroup, uint64_t a, uint64_t b, uint64_t c);
void IOReportMergeChannels(CFMutableDictionaryRef into, CFMutableDictionaryRef from, CFTypeRef unused);
CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef sub, CFMutableDictionaryRef channels, CFTypeRef unused);
CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef prev, CFDictionaryRef cur, CFTypeRef unused);

CFStringRef IOReportChannelGetGroup(CFDictionaryRef channel);
CFStringRef IOReportChannelGetSubGroup(CFDictionaryRef channel);
CFStringRef IOReportChannelGetChannelName(CFDictionaryRef channel);
CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef channel);
int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef channel, int32_t index);
int32_t IOReportStateGetCount(CFDictionaryRef channel);
CFStringRef IOReportStateGetNameForIndex(CFDictionaryRef channel, int32_t index);
int64_t IOReportStateGetResidency(CFDictionaryRef channel, int32_t index);

CF_IMPLICIT_BRIDGING_DISABLED

// 带输出参数，不能放在自动桥接区里。
IOReportSubscriptionRef IOReportCreateSubscription(void *unused, CFMutableDictionaryRef desired, CFMutableDictionaryRef *subscribed, uint64_t channelID, CFTypeRef unused2);

#endif
