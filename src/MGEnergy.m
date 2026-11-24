//
//  MGEnergy.m
//  MonitorGent
//

#import "MGEnergy.h"
#include <dlfcn.h>
#include <string.h>

#pragma mark - IOReport 符号

typedef CFMutableDictionaryRef (*MGCopyChannelsFn)(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t);
typedef void *(*MGCreateSubscriptionFn)(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
typedef CFDictionaryRef (*MGCreateSamplesFn)(void *, CFMutableDictionaryRef, CFTypeRef);
typedef CFDictionaryRef (*MGCreateDeltaFn)(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
typedef CFStringRef (*MGChannelStringFn)(CFDictionaryRef);
typedef int64_t (*MGSimpleGetValueFn)(CFDictionaryRef, int32_t);

@implementation MGEnergySampler {
    void *_handle;
    MGCopyChannelsFn _copyChannels;
    MGCreateSubscriptionFn _createSubscription;
    MGCreateSamplesFn _createSamples;
    MGCreateDeltaFn _createDelta;
    MGChannelStringFn _getChannelName;
    MGChannelStringFn _getUnitLabel;
    MGSimpleGetValueFn _getIntegerValue;

    void *_subscription;
    CFMutableDictionaryRef _subscribed;   // 已订阅的通道描述
    CFDictionaryRef _previous;            // 上一帧样本
    CFTimeInterval _previousTime;
    BOOL _started;
}

- (BOOL)available {
    return _started && _subscription != NULL && _subscribed != NULL;
}

- (BOOL)start {
    if (_started) return YES;

    _handle = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW);
    if (!_handle) return NO;

    _copyChannels        = (MGCopyChannelsFn)dlsym(_handle, "IOReportCopyChannelsInGroup");
    _createSubscription  = (MGCreateSubscriptionFn)dlsym(_handle, "IOReportCreateSubscription");
    _createSamples       = (MGCreateSamplesFn)dlsym(_handle, "IOReportCreateSamples");
    _createDelta         = (MGCreateDeltaFn)dlsym(_handle, "IOReportCreateSamplesDelta");
    _getChannelName      = (MGChannelStringFn)dlsym(_handle, "IOReportChannelGetChannelName");
    _getUnitLabel        = (MGChannelStringFn)dlsym(_handle, "IOReportChannelGetUnitLabel");
    _getIntegerValue     = (MGSimpleGetValueFn)dlsym(_handle, "IOReportSimpleGetIntegerValue");

    if (!_copyChannels || !_createSubscription || !_createSamples || !_createDelta ||
        !_getChannelName || !_getUnitLabel || !_getIntegerValue) {
        return NO;
    }

    CFMutableDictionaryRef desired = _copyChannels(CFSTR("Energy Model"), NULL, 0, 0, 0);
    if (!desired) return NO;

    CFMutableDictionaryRef subscribed = NULL;
    _subscription = _createSubscription(NULL, desired, &subscribed, 0, NULL);
    CFRelease(desired);
    if (!_subscription || !subscribed) {
        if (subscribed) CFRelease(subscribed);
        _subscription = NULL;
        return NO;
    }
    _subscribed = subscribed;

    _previous = _createSamples(_subscription, _subscribed, NULL);
    _previousTime = CACurrentMediaTime();
    _started = (_previous != NULL);
    return _started;
}

- (void)stop {
    if (_previous) { CFRelease(_previous); _previous = NULL; }
    if (_subscribed) { CFRelease(_subscribed); _subscribed = NULL; }
    // 订阅对象由 IOReport 自行管理，不主动释放
    _subscription = NULL;
    if (_handle) { dlclose(_handle); _handle = NULL; }
    _started = NO;
}

- (void)dealloc {
    [self stop];
}

static void mg_cfstr(CFStringRef s, char *buf, size_t size) {
    buf[0] = 0;
    if (s) CFStringGetCString(s, buf, size, kCFStringEncodingUTF8);
}

- (BOOL)sample:(MGEnergySample *)out {
    if (!out) return NO;
    memset(out, 0, sizeof(*out));
    if (![self available] || !_previous) return NO;

    CFDictionaryRef current = _createSamples(_subscription, _subscribed, NULL);
    if (!current) return NO;

    CFDictionaryRef delta = _createDelta(_previous, current, NULL);
    CFRelease(_previous);
    _previous = current;          // 当前帧成为下一轮的基准
    if (!delta) return NO;

    CFTimeInterval now = CACurrentMediaTime();
    double elapsed = now - _previousTime;
    _previousTime = now;
    if (elapsed < 0.05) {         // 间隔过短会放大噪声
        CFRelease(delta);
        return NO;
    }

    CFArrayRef channels = (CFArrayRef)CFDictionaryGetValue(delta, CFSTR("IOReportChannels"));
    if (!channels) { CFRelease(delta); return NO; }

    NSMutableDictionary<NSString *, NSNumber *> *watts = [NSMutableDictionary dictionary];
    CFIndex n = CFArrayGetCount(channels);

    for (CFIndex i = 0; i < n; i++) {
        CFDictionaryRef ch = (CFDictionaryRef)CFArrayGetValueAtIndex(channels, i);
        char name[128], unit[16];
        mg_cfstr(_getChannelName(ch), name, sizeof(name));
        mg_cfstr(_getUnitLabel(ch), unit, sizeof(unit));
        if (!name[0] || !unit[0]) continue;

        // 只有能量类通道能换算成功率；状态/计数通道直接跳过
        double jouleScale = 0;
        if (strcmp(unit, "mJ") == 0)      jouleScale = 1e-3;
        else if (strcmp(unit, "uJ") == 0) jouleScale = 1e-6;
        else if (strcmp(unit, "nJ") == 0) jouleScale = 1e-9;
        else continue;

        int64_t raw = _getIntegerValue(ch, 0);
        if (raw < 0) continue;

        double w = (double)raw * jouleScale / elapsed;
        if (w < 0 || w > 2000) continue;   // 明显异常值丢弃

        // 同名通道偶有多条（不同单位），累加
        NSString *key = [NSString stringWithUTF8String:name];
        watts[key] = @(watts[key].doubleValue + w);
        out->channelCount++;
    }

    // 优先用官方汇总通道，避免把子核重复相加
    double cpu = watts[@"CPU Energy"].doubleValue;
    if (cpu <= 0) {
        double p = watts[@"PCPU"].doubleValue;
        double e = watts[@"ECPU"].doubleValue;
        if (p > 0 || e > 0) {
            cpu = p + e;
        } else {
            for (NSString *k in watts) {
                if ([k hasPrefix:@"PACC"] || [k hasPrefix:@"EACC"]) cpu += watts[k].doubleValue;
            }
        }
    }

    double gpu = watts[@"GPU Energy"].doubleValue;
    if (gpu <= 0) gpu = watts[@"GPU"].doubleValue;

    double ane = watts[@"ANE"].doubleValue;
    if (ane <= 0) ane = watts[@"ANE Energy"].doubleValue;

    double dram = watts[@"DRAM"].doubleValue;
    if (dram <= 0) dram = watts[@"DRAM Energy"].doubleValue;

    out->cpu = cpu;
    out->gpu = gpu;
    out->ane = ane;
    out->dram = dram;
    out->soc = cpu + gpu + ane + dram;
    out->elapsed = elapsed;

    CFRelease(delta);
    return out->channelCount > 0;
}

@end
