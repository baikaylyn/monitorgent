//
//  MGFreqProbe.m
//  MonitorGent
//

#import "MGFreqProbe.h"
#import <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <string.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

#pragma mark - IOReport 符号

typedef CFMutableDictionaryRef (*MGCopyChannelsFn)(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t);
typedef void *(*MGCreateSubscriptionFn)(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
typedef CFDictionaryRef (*MGCreateSamplesFn)(void *, CFMutableDictionaryRef, CFTypeRef);
typedef CFStringRef (*MGChannelStringFn)(CFDictionaryRef);
typedef int32_t (*MGStateCountFn)(CFDictionaryRef);
typedef int64_t (*MGStateResidencyFn)(CFDictionaryRef, int32_t);

static const int kMGMaxStates = 64;

@implementation MGFreqSample
- (instancetype)init {
    self = [super init];
    if (self) {
        _pMHz = NAN;
        _eMHz = NAN;
        _pMaxMHz = NAN;
        _eMaxMHz = NAN;
    }
    return self;
}
@end

/// 「CPU Stats」组里有两个同名通道（DVFS 电压状态 与 核心性能等级），
/// 只有子组为 CPU Complex Voltage States 的那串才和 voltage-states 表一一对应。
static BOOL MGIsDVFSChannel(CFDictionaryRef ch, MGChannelStringFn getName, MGChannelStringFn getSub) {
    if (!ch || !getName) return NO;
    char name[128] = {0};
    CFStringRef n = getName(ch);
    if (n) CFStringGetCString(n, name, sizeof(name), kCFStringEncodingUTF8);
    if (strcmp(name, "PCPU") != 0 && strcmp(name, "ECPU") != 0) return NO;
    if (getSub) {
        char sub[160] = {0};
        CFStringRef sv = getSub(ch);
        if (sv) CFStringGetCString(sv, sub, sizeof(sub), kCFStringEncodingUTF8);
        if (sub[0] && !strstr(sub, "Voltage States")) return NO;
    }
    return YES;
}

@implementation MGFreqProbe {
    void *_handle;
    MGCopyChannelsFn _copyChannels;
    MGCreateSubscriptionFn _createSubscription;
    MGCreateSamplesFn _createSamples;
    MGChannelStringFn _getChannelName;
    MGChannelStringFn _getSubGroup;
    MGStateCountFn _stateCount;
    MGStateResidencyFn _stateResidency;

    void *_subscription;
    CFMutableDictionaryRef _subscribed;
    CFDictionaryRef _previous;

    double _pTable[kMGMaxStates];
    double _eTable[kMGMaxStates];
    int _pTableCount;
    int _eTableCount;
    int _pStateCount;
    int _eStateCount;
    BOOL _started;

    int64_t _prevP[kMGMaxStates];
    int64_t _prevE[kMGMaxStates];
    BOOL _hasPrev;
}

- (BOOL)available { return _started; }

#pragma mark DVFS 表

/// 从设备树读 voltage-states* 属性，解析成 MHz 数组（(频率, 电压) 交替的 32 位对）
static NSArray<NSNumber *> *MGParseVoltageStates(CFDataRef data) {
    if (!data) return nil;
    CFIndex len = CFDataGetLength(data);
    if (len < 8 || len % 8 != 0) return nil;
    const uint8_t *bytes = CFDataGetBytePtr(data);
    CFIndex pairs = len / 8;

    NSMutableArray<NSNumber *> *out = [NSMutableArray arrayWithCapacity:pairs];
    for (CFIndex i = 0; i < pairs; i++) {
        uint32_t raw = 0;
        memcpy(&raw, bytes + i * 8, 4);
        double mhz;
        if (raw > 10000000) mhz = raw / 1e6;        // 单位 Hz
        else mhz = raw / 1000.0;                    // 单位 kHz
        [out addObject:@(mhz)];
    }

    // 必须是递增的频率表，否则不是 DVFS
    double prev = -1;
    for (NSNumber *n in out) {
        if (n.doubleValue <= prev && n.doubleValue != 0) return nil;
        prev = n.doubleValue;
    }
    return out;
}

/// 扫描 AppleARMIODevice，收集所有 voltage-states* 表
static NSMutableArray<NSDictionary *> *MGCollectDVTables(void) {
    NSMutableArray *tables = [NSMutableArray array];

    // 这些属性挂在设备树平面（pmgr 节点）上，只查 IOService 平面是拿不到的
    io_registry_entry_t root = IORegistryEntryFromPath(kIOMainPortDefault,
                                                       "IODeviceTree:/");
    if (!root) return tables;

    io_iterator_t iter = 0;
    if (IORegistryEntryCreateIterator(root, kIODeviceTreePlane,
                                      kIORegistryIterateRecursively, &iter) != KERN_SUCCESS) {
        IOObjectRelease(root);
        return tables;
    }
    IOObjectRelease(root);

    io_object_t entry;
    while ((entry = IOIteratorNext(iter))) {
        CFMutableDictionaryRef props = NULL;
        if (IORegistryEntryCreateCFProperties(entry, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS && props) {
            NSDictionary *dict = (__bridge_transfer NSDictionary *)props;
            for (NSString *key in dict) {
                if (![key hasPrefix:@"voltage-states"]) continue;
                id value = dict[key];
                if (![value isKindOfClass:NSData.class]) continue;
                NSArray<NSNumber *> *freqs = MGParseVoltageStates((__bridge CFDataRef)value);
                if (freqs.count < 2) continue;
                [tables addObject:@{@"name": key, @"freqs": freqs}];
            }
        } else if (props) {
            CFRelease(props);
        }
        IOObjectRelease(entry);
    }
    IOObjectRelease(iter);
    return tables;
}

/// 按状态数挑表：优先 -sram 变体（真正的 DVFS 表），其次频率上限合理的
static NSArray<NSNumber *> *MGPickTable(NSArray<NSDictionary *> *tables, int stateCount) {
    NSMutableArray *candidates = [NSMutableArray array];
    for (NSDictionary *t in tables) {
        NSArray<NSNumber *> *freqs = t[@"freqs"];
        if ((int)freqs.count != stateCount) continue;
        [candidates addObject:t];
    }
    if (candidates.count == 0) return nil;

    NSDictionary *best = nil;
    for (NSDictionary *t in candidates) {
        if ([t[@"name"] hasSuffix:@"-sram"]) { best = t; break; }
    }
    if (!best) best = candidates.firstObject;
    return best[@"freqs"];
}

#pragma mark 生命周期

- (BOOL)start {
    if (_started) return YES;

    _handle = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW);
    if (!_handle) return NO;

    _copyChannels       = (MGCopyChannelsFn)dlsym(_handle, "IOReportCopyChannelsInGroup");
    _createSubscription = (MGCreateSubscriptionFn)dlsym(_handle, "IOReportCreateSubscription");
    _createSamples      = (MGCreateSamplesFn)dlsym(_handle, "IOReportCreateSamples");
    _getChannelName     = (MGChannelStringFn)dlsym(_handle, "IOReportChannelGetChannelName");
    _getSubGroup        = (MGChannelStringFn)dlsym(_handle, "IOReportChannelGetSubGroup");
    _stateCount         = (MGStateCountFn)dlsym(_handle, "IOReportStateGetCount");
    _stateResidency     = (MGStateResidencyFn)dlsym(_handle, "IOReportStateGetResidency");

    if (!_copyChannels || !_createSubscription || !_createSamples ||
        !_getChannelName || !_stateCount || !_stateResidency) {
        return NO;
    }

    CFMutableDictionaryRef desired = _copyChannels(CFSTR("CPU Stats"), NULL, 0, 0, 0);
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

    // 取一帧，确定两个集群的状态数
    CFDictionaryRef first = _createSamples(_subscription, _subscribed, NULL);
    if (!first) return NO;
    CFArrayRef channels = (CFArrayRef)CFDictionaryGetValue(first, CFSTR("IOReportChannels"));
    if (channels) {
        for (CFIndex i = 0; i < CFArrayGetCount(channels); i++) {
            CFDictionaryRef ch = (CFDictionaryRef)CFArrayGetValueAtIndex(channels, i);
            if (!MGIsDVFSChannel(ch, _getChannelName, _getSubGroup)) continue;
            char name[128] = {0};
            CFStringRef s = _getChannelName(ch);
            if (s) CFStringGetCString(s, name, sizeof(name), kCFStringEncodingUTF8);
            if (strcmp(name, "PCPU") == 0) _pStateCount = _stateCount(ch);
            else if (strcmp(name, "ECPU") == 0) _eStateCount = _stateCount(ch);
        }
    }
    _previous = first;

    if (channels) {
        for (CFIndex i = 0; i < CFArrayGetCount(channels); i++) {
            CFDictionaryRef ch = (CFDictionaryRef)CFArrayGetValueAtIndex(channels, i);
            if (!MGIsDVFSChannel(ch, _getChannelName, _getSubGroup)) continue;
            char name[128] = {0};
            CFStringRef cs = _getChannelName(ch);
            if (cs) CFStringGetCString(cs, name, sizeof(name), kCFStringEncodingUTF8);
            if (strcmp(name, "PCPU") == 0) {
                for (int q = 0; q < _pStateCount && q < kMGMaxStates; q++)
                    _prevP[q] = _stateResidency(ch, q);
                _hasPrev = YES;
            } else if (strcmp(name, "ECPU") == 0) {
                for (int q = 0; q < _eStateCount && q < kMGMaxStates; q++)
                    _prevE[q] = _stateResidency(ch, q);
                _hasPrev = YES;
            }
        }
    }

    if (_pStateCount <= 0 && _eStateCount <= 0) return NO;

    NSArray<NSDictionary *> *tables = MGCollectDVTables();
    if (getenv("MG_DEBUG_FREQ")) {
        fprintf(stderr, "[freq] PCPU states=%d ECPU states=%d, 找到 %lu 张表\n",
                _pStateCount, _eStateCount, (unsigned long)tables.count);
        for (NSDictionary *t in tables) {
            NSArray *f = t[@"freqs"];
            fprintf(stderr, "[freq]   %-26s n=%2lu  %.0f…%.0f MHz\n",
                    [t[@"name"] UTF8String], (unsigned long)f.count,
                    [f.firstObject doubleValue], [f.lastObject doubleValue]);
        }
    }
    NSArray<NSNumber *> *pTable = MGPickTable(tables, _pStateCount);
    NSArray<NSNumber *> *eTable = MGPickTable(tables, _eStateCount);

    _pTableCount = (int)MIN(pTable.count, (NSUInteger)kMGMaxStates);
    for (int i = 0; i < _pTableCount; i++) _pTable[i] = pTable[i].doubleValue;
    _eTableCount = (int)MIN(eTable.count, (NSUInteger)kMGMaxStates);
    for (int i = 0; i < _eTableCount; i++) _eTable[i] = eTable[i].doubleValue;

    _started = (_pTableCount > 0 || _eTableCount > 0);
    return _started;
}

- (void)stop {
    if (_previous) { CFRelease(_previous); _previous = NULL; }
    if (_subscribed) { CFRelease(_subscribed); _subscribed = NULL; }
    _subscription = NULL;
    if (_handle) { dlclose(_handle); _handle = NULL; }
    _started = NO;
}

- (void)dealloc { [self stop]; }

#pragma mark 采样

- (BOOL)sample:(MGFreqSample *)out {
    if (!out) return NO;
    if (!_started || !_previous) return NO;

    CFDictionaryRef current = _createSamples(_subscription, _subscribed, NULL);
    if (!current) return NO;
    CFArrayRef channels = (CFArrayRef)CFDictionaryGetValue(current, CFSTR("IOReportChannels"));
    if (!channels) { CFRelease(current); return NO; }

    __block double pSum = 0, pWeight = 0, eSum = 0, eWeight = 0;

    for (CFIndex i = 0; i < CFArrayGetCount(channels); i++) {
        CFDictionaryRef ch = (CFDictionaryRef)CFArrayGetValueAtIndex(channels, i);
        if (!MGIsDVFSChannel(ch, _getChannelName, _getSubGroup)) continue;
        char name[128] = {0};
        CFStringRef s = _getChannelName(ch);
        if (s) CFStringGetCString(s, name, sizeof(name), kCFStringEncodingUTF8);
        BOOL isP = (strcmp(name, "PCPU") == 0);
        BOOL isE = (strcmp(name, "ECPU") == 0);
        if (!isP && !isE) continue;

        const double *table = isP ? _pTable : _eTable;
        int tableCount = isP ? _pTableCount : _eTableCount;
        if (tableCount <= 0) continue;

        int count = _stateCount(ch);
        if (count > kMGMaxStates) count = kMGMaxStates;
        for (int q = 0; q < count; q++) {
            int64_t residency = _stateResidency(ch, q);
            int64_t prev = isP ? _prevP[q] : _prevE[q];
            int64_t delta = residency - prev;
            if (delta < 0) delta = residency;   // 计数器重置
            if (isP) _prevP[q] = residency; else _prevE[q] = residency;
            if (delta <= 0) continue;

            int idx = (q < tableCount) ? q : tableCount - 1;
            double freq = table[idx];
            if (isP) { pSum += (double)delta * freq; pWeight += (double)delta; }
            else     { eSum += (double)delta * freq; eWeight += (double)delta; }
        }
    }

    if (_previous) CFRelease(_previous);
    _previous = current;

    out.pMHz = pWeight > 0 ? pSum / pWeight : NAN;
    out.eMHz = eWeight > 0 ? eSum / eWeight : NAN;
    out.pMaxMHz = _pTableCount > 0 ? _pTable[_pTableCount - 1] : NAN;
    out.eMaxMHz = _eTableCount > 0 ? _eTable[_eTableCount - 1] : NAN;
    return (pWeight > 0 || eWeight > 0);
}

@end
