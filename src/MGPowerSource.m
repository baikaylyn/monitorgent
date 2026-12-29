//
//  MGPowerSource.m
//  MonitorGent
//

#import "MGPowerSource.h"
#import <IOKit/IOKitLib.h>

#pragma mark - Helpers

static id mg_val(CFDictionaryRef d, CFStringRef key) {
    if (!d) return nil;
    CFTypeRef v = CFDictionaryGetValue(d, key);
    return v ? (__bridge id)v : nil;
}

static double mg_num(CFDictionaryRef d, CFStringRef key, double fallback) {
    id v = mg_val(d, key);
    if ([v isKindOfClass:NSNumber.class]) return [(NSNumber *)v doubleValue];
    if ([v isKindOfClass:NSString.class]) return [(NSString *)v doubleValue];
    return fallback;
}

static NSInteger mg_int(CFDictionaryRef d, CFStringRef key, NSInteger fallback) {
    id v = mg_val(d, key);
    if ([v isKindOfClass:NSNumber.class]) return [(NSNumber *)v integerValue];
    if ([v isKindOfClass:NSString.class]) return [(NSString *)v integerValue];
    return fallback;
}

static NSString *mg_str(CFDictionaryRef d, CFStringRef key) {
    id v = mg_val(d, key);
    if ([v isKindOfClass:NSString.class]) return (NSString *)v;
    if ([v isKindOfClass:NSNumber.class]) return [(NSNumber *)v stringValue];
    return @"";
}

static NSString *mg_role_text(MGPowerRole role) {
    switch (role) {
        case MGPowerRoleSource: return @"Source";
        case MGPowerRoleSink:   return @"Sink";
        default:                return @"未知";
    }
}

static void mg_copy_counts(MGPowerPortInfo *p, CFDictionaryRef ctrl) {
    if (!ctrl) return;
    p.fetStatus = mg_int(ctrl, CFSTR("PortControllerFetStatus"), p.fetStatus);
    p.maxPowerW = mg_num(ctrl, CFSTR("PortControllerMaxPower"), 0) / 1000.0;
    p.npdos = mg_int(ctrl, CFSTR("PortControllerNPDOs"), p.npdos);
    p.portMode = mg_int(ctrl, CFSTR("PortControllerPortMode"), p.portMode);
    p.attachCount = mg_int(ctrl, CFSTR("PortControllerAttachCount"), p.attachCount);
    p.detachCount = mg_int(ctrl, CFSTR("PortControllerDetachCount"), p.detachCount);
    p.pwrRoleSwapCount = mg_int(ctrl, CFSTR("PortControllerPwrRoleSwapCount"), 0);
    p.pwrRoleSwapFailCount = mg_int(ctrl, CFSTR("PortControllerPwrRoleSwapFailCount"), 0);
    p.dataRoleSwapCount = mg_int(ctrl, CFSTR("PortControllerDataRoleSwapCount"), 0);
    p.dataRoleSwapFailCount = mg_int(ctrl, CFSTR("PortControllerDataRoleSwapFailCount"), 0);
    p.fetEnableFailCount = mg_int(ctrl, CFSTR("PortControllerInpFetEnFailCount"), 0);
    p.hvRecoveryCount = mg_int(ctrl, CFSTR("PortControllerHvEnRecoveryCount"), 0);
    p.hardResetCount = mg_int(ctrl, CFSTR("PortControllerHardResetCount"), 0);
    p.shortDetectCount = mg_int(ctrl, CFSTR("PortControllerShortDetectCount"), 0);
}

#pragma mark - Models

@implementation MGPowerPortInfo
- (instancetype)init {
    self = [super init];
    if (self) {
        _name = @"端口";
        _roleText = @"未知";
    }
    return self;
}
@end

@implementation MGPowerSourceInfo
- (instancetype)init {
    self = [super init];
    if (self) {
        _adapterDesc = @"";
        _pdMenuVoltages = @[];
        _ports = @[];
        _reversePorts = @[];
        _roleSummary = @"—";
        _reverseSignature = @"";
    }
    return self;
}
@end

@implementation MGThunderboltPortInfo
@end

@implementation MGUSBDeviceInfo
@end

@implementation MGInterfaceInfo
- (instancetype)init {
    self = [super init];
    if (self) {
        _thunderboltPorts = @[];
        _usbDevices = @[];
        _docksSummary = @"";
    }
    return self;
}
@end

#pragma mark - Power source

@implementation MGPowerSource

+ (MGPowerSourceInfo *)parseSmartBatteryProperties:(CFDictionaryRef)props {
    MGPowerSourceInfo *info = [[MGPowerSourceInfo alloc] init];
    if (!props) return info;
    info.available = YES;

    CFDictionaryRef ad = NULL;
    id adObj = mg_val(props, CFSTR("AdapterDetails"));
    if ([adObj isKindOfClass:NSDictionary.class]) ad = (__bridge CFDictionaryRef)adObj;
    if (!ad) {
        id rawAd = mg_val(props, CFSTR("AppleRawAdapterDetails"));
        if ([rawAd isKindOfClass:NSArray.class] && [(NSArray *)rawAd count] > 0 &&
            [[(NSArray *)rawAd firstObject] isKindOfClass:NSDictionary.class]) {
            ad = (__bridge CFDictionaryRef)[(NSArray *)rawAd firstObject];
        }
    }
    if (ad) {
        info.adapterWatts = mg_int(ad, CFSTR("Watts"), 0);
        info.adapterMaxWatts = info.adapterWatts;
        info.adapterDesc = mg_str(ad, CFSTR("Description"));
        info.adapterFamilyCode = (NSInteger)mg_num(ad, CFSTR("FamilyCode"), 0);
        info.negotiatedVoltageV = mg_num(ad, CFSTR("AdapterVoltage"), 0) / 1000.0;
        info.negotiatedCurrentA = mg_num(ad, CFSTR("Current"), 0) / 1000.0;
        NSMutableArray<NSNumber *> *menu = [NSMutableArray array];
        id menuObj = mg_val(ad, CFSTR("UsbHvcMenu"));
        if ([menuObj isKindOfClass:NSArray.class]) {
            int bestW = info.adapterMaxWatts;
            for (id slot in (NSArray *)menuObj) {
                if (![slot isKindOfClass:NSDictionary.class]) continue;
                CFDictionaryRef sd = (__bridge CFDictionaryRef)slot;
                double mv = mg_num(sd, CFSTR("MaxVoltage"), 0);
                double ma = mg_num(sd, CFSTR("MaxCurrent"), 0);
                if (mv > 0) [menu addObject:@(mv / 1000.0)];
                if (mv > 0 && ma > 0) {
                    int w = (int)llround(mv * ma / 1000000.0);
                    if (w > bestW) bestW = w;
                }
            }
            if (bestW > info.adapterMaxWatts) info.adapterMaxWatts = bestW;
        }
        info.pdMenuVoltages = [menu copy];
    }

    id teleObj = mg_val(props, CFSTR("PowerTelemetryData"));
    if ([teleObj isKindOfClass:NSDictionary.class]) {
        CFDictionaryRef t = (__bridge CFDictionaryRef)teleObj;
        info.systemPowerInW = mg_num(t, CFSTR("SystemPowerIn"), NAN) / 1000.0;
        info.systemVoltageV = mg_num(t, CFSTR("SystemVoltageIn"), NAN) / 1000.0;
        info.systemCurrentA = mg_num(t, CFSTR("SystemCurrentIn"), NAN) / 1000.0;
        info.systemLoadW = mg_num(t, CFSTR("SystemLoad"), NAN) / 1000.0;
        info.batteryPowerW = mg_num(t, CFSTR("BatteryPower"), NAN) / 1000.0;
    } else {
        info.systemPowerInW = NAN;
        info.systemVoltageV = NAN;
        info.systemCurrentA = NAN;
        info.systemLoadW = NAN;
        info.batteryPowerW = NAN;
    }

    NSArray *outs = nil;
    id outObj = mg_val(props, CFSTR("PowerOutDetails"));
    if ([outObj isKindOfClass:NSArray.class]) outs = (NSArray *)outObj;
    NSArray *ctrls = nil;
    id ctrlObj = mg_val(props, CFSTR("PortControllerInfo"));
    if ([ctrlObj isKindOfClass:NSArray.class]) ctrls = (NSArray *)ctrlObj;
    NSArray *feds = nil;
    id fedObj = mg_val(props, CFSTR("FedDetails"));
    if ([fedObj isKindOfClass:NSArray.class]) feds = (NSArray *)fedObj;

    NSUInteger count = MAX(MAX(outs.count, ctrls.count), feds.count);
    NSMutableArray<MGPowerPortInfo *> *ports = [NSMutableArray arrayWithCapacity:count];

    // 角色口径（实测 2026-12-29 · MacBook Air M4）：
    //   FedPortPowerRole == 1 对应 Source（两个 USB-C 口，未外接）
    //   FedPortPowerRole == 0 对应 Sink（接着 70W 充电器的那一路，外部供电 ExternalConnected=1）
    // 原设计文档把 0 写成 Source，和真实端口数据相反；这里按实测校准：
    //   反向供电 = 端口角色为 Source 且 FedExternalConnected == 1（对外供电的同时检测到外部连接）。
    // 这样本机正常充电/接扩展坞时三路都不会误报，而一旦端口被外部电源倒灌即可命中。
    for (NSUInteger i = 0; i < count; i++) {
        NSDictionary *outDict = nil;
        for (id o in outs) {
            if (![o isKindOfClass:NSDictionary.class]) continue;
            if (mg_int((__bridge CFDictionaryRef)o, CFSTR("PortIndex"), -1) == (NSInteger)i + 1) {
                outDict = o;
                break;
            }
        }
        NSDictionary *ctrlDict = (i < ctrls.count && [ctrls[i] isKindOfClass:NSDictionary.class]) ? ctrls[i] : nil;
        NSDictionary *fedDict = (i < feds.count && [feds[i] isKindOfClass:NSDictionary.class]) ? feds[i] : nil;
        if (!outDict && !ctrlDict && !fedDict) continue;

        MGPowerPortInfo *p = [[MGPowerPortInfo alloc] init];
        p.portIndex = (NSInteger)i + 1;
        CFDictionaryRef od = outDict ? (__bridge CFDictionaryRef)outDict : NULL;
        CFDictionaryRef cd = ctrlDict ? (__bridge CFDictionaryRef)ctrlDict : NULL;
        CFDictionaryRef fd = fedDict ? (__bridge CFDictionaryRef)fedDict : NULL;

        if (cd) mg_copy_counts(p, cd);

        if (od) {
            double w = mg_num(od, CFSTR("Watts"), NAN);
            if (isnan(w)) w = mg_num(od, CFSTR("FilteredPower"), 0);
            p.watts = w / 1000.0;
            p.currentA = mg_num(od, CFSTR("Current"), 0) / 1000.0;
            p.voltageV = mg_num(od, CFSTR("AdapterVoltage"), 0) / 1000.0;
            p.configuredVoltageV = mg_num(od, CFSTR("ConfiguredVoltage"), 0) / 1000.0;
            p.configuredCurrentA = mg_num(od, CFSTR("ConfiguredCurrent"), 0) / 1000.0;
            p.pdPowerW = mg_num(od, CFSTR("PDPowermW"), 0) / 1000.0;
            p.vconnW = mg_num(od, CFSTR("VConnPower"), 0) / 1000.0;
            p.name = [NSString stringWithFormat:@"USB-C @%ld", (long)p.portIndex];
        } else {
            p.watts = NAN;
            if (p.maxPowerW > 0) {
                p.name = @"电源口";
            } else {
                p.name = [NSString stringWithFormat:@"端口 %ld", (long)p.portIndex];
            }
        }

        if (fd) {
            NSInteger rawRole = mg_int(fd, CFSTR("FedPortPowerRole"), -1);
            p.rawPowerRole = rawRole;
            if (rawRole == 1) p.role = MGPowerRoleSource;
            else if (rawRole == 0) p.role = MGPowerRoleSink;
            else p.role = MGPowerRoleUnknown;
            p.externalConnected = mg_int(fd, CFSTR("FedExternalConnected"), 0) != 0;
        } else {
            p.rawPowerRole = -1;
            p.role = MGPowerRoleUnknown;
            p.externalConnected = NO;
        }
        p.roleText = mg_role_text(p.role);
        p.reversePower = (p.role == MGPowerRoleSource && p.externalConnected);

        [ports addObject:p];
    }
    info.ports = [ports copy];

    NSMutableArray<NSString *> *roles = [NSMutableArray arrayWithCapacity:ports.count];
    NSMutableArray<MGPowerPortInfo *> *reverse = [NSMutableArray array];
    NSMutableArray<NSString *> *sig = [NSMutableArray array];
    NSInteger pwrSwap = 0, pwrFail = 0, dataSwap = 0, fetFail = 0, hv = 0, hard = 0, shrt = 0;
    for (MGPowerPortInfo *p in ports) {
        [roles addObject:p.roleText];
        pwrSwap += p.pwrRoleSwapCount;
        pwrFail += p.pwrRoleSwapFailCount;
        dataSwap += p.dataRoleSwapCount;
        fetFail += p.fetEnableFailCount;
        hv += p.hvRecoveryCount;
        hard += p.hardResetCount;
        shrt += p.shortDetectCount;
        if (p.reversePower) {
            [reverse addObject:p];
            [sig addObject:[NSString stringWithFormat:@"%ld", (long)p.portIndex]];
        }
    }
    info.roleSummary = roles.count ? [roles componentsJoinedByString:@" / "] : @"—";
    info.reversePorts = [reverse copy];
    info.reversePowerActive = reverse.count > 0;
    info.reverseSignature = [sig componentsJoinedByString:@","];
    info.totalPwrRoleSwapCount = pwrSwap;
    info.totalPwrRoleSwapFailCount = pwrFail;
    info.totalDataRoleSwapCount = dataSwap;
    info.totalFetEnableFailCount = fetFail;
    info.totalHvRecoveryCount = hv;
    info.totalHardResetCount = hard;
    info.totalShortDetectCount = shrt;
    info.protectionAbnormal = (fetFail > 0 || hv > 0 || hard > 0 || shrt > 0);
    return info;
}

+ (MGPowerSourceInfo *)readPowerSource {
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault,
                                                      IOServiceMatching("AppleSmartBattery"));
    if (!service) return [[MGPowerSourceInfo alloc] init];
    CFMutableDictionaryRef props = NULL;
    IORegistryEntryCreateCFProperties(service, &props, kCFAllocatorDefault, 0);
    IOObjectRelease(service);
    if (!props) return [[MGPowerSourceInfo alloc] init];
    MGPowerSourceInfo *info = [self parseSmartBatteryProperties:props];
    CFRelease(props);
    return info;
}

#pragma mark - Interfaces

static double mg_usb_speed_mbps(NSString *s) {
    NSString *v = s.lowercaseString;
    if ([v containsString:@"super_speed_plus"]) return 20000;
    if ([v containsString:@"super_speed"]) return 5000;
    if ([v containsString:@"high_speed"]) return 480;
    if ([v containsString:@"full_speed"]) return 12;
    if ([v containsString:@"low_speed"]) return 1.5;
    return 0;
}

static NSString *mg_usb_speed_text(NSString *raw) {
    double mbps = mg_usb_speed_mbps(raw);
    if (mbps >= 20000) return @"20 Gb/s";
    if (mbps >= 5000) return @"5 Gb/s";
    if (mbps >= 480) return @"480 Mb/s";
    if (mbps >= 12) return @"12 Mb/s";
    if (mbps > 0) return @"1.5 Mb/s";
    return raw.length ? raw : @"—";
}

static void mg_walk_usb(NSArray *nodes, NSInteger depth, NSMutableArray<MGUSBDeviceInfo *> *out) {
    for (id obj in nodes) {
        if (![obj isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *d = (NSDictionary *)obj;
        NSString *name = [d[@"_name"] isKindOfClass:NSString.class] ? d[@"_name"] : @"";
        if (!name.length) continue;
        if (d[@"host_controller"] != nil) {
            // 根总线（USB31Bus 等）不是设备，只往下遍历
            id items = d[@"_items"];
            if ([items isKindOfClass:NSArray.class]) mg_walk_usb(items, depth + 1, out);
            continue;
        }
        MGUSBDeviceInfo *dev = [[MGUSBDeviceInfo alloc] init];
        dev.name = name;
        dev.manufacturer = [d[@"manufacturer"] isKindOfClass:NSString.class] ? d[@"manufacturer"] : @"";
        dev.vendorID = [d[@"vendor_id"] isKindOfClass:NSString.class] ? d[@"vendor_id"] : @"";
        dev.productID = [d[@"product_id"] isKindOfClass:NSString.class] ? d[@"product_id"] : @"";
        dev.speedText = mg_usb_speed_text([d[@"device_speed"] isKindOfClass:NSString.class] ? d[@"device_speed"] : @"");
        dev.speedMbps = mg_usb_speed_mbps([d[@"device_speed"] isKindOfClass:NSString.class] ? d[@"device_speed"] : @"");
        dev.busPowerMA = [[d[@"bus_power"] description] intValue];
        dev.busPowerUsedMA = [[d[@"bus_power_used"] description] intValue];
        dev.depth = depth;
        id items = d[@"_items"];
        BOOL hasChildren = [items isKindOfClass:NSArray.class] && [(NSArray *)items count] > 0;
        dev.isHub = hasChildren || [name.lowercaseString containsString:@"hub"];
        [out addObject:dev];
        if (hasChildren) mg_walk_usb(items, depth + 1, out);
    }
}

+ (MGInterfaceInfo *)readInterfaceInfo {
    MGInterfaceInfo *info = [[MGInterfaceInfo alloc] init];
    NSTask *task = [[NSTask alloc] init];
    task.launchPath = @"/usr/sbin/system_profiler";
    task.arguments = @[@"SPThunderboltDataType", @"SPUSBDataType", @"-json"];
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = [NSPipe pipe];
    @try {
        [task launch];
        [task waitUntilExit];
    } @catch (NSException *e) {
        return info;
    }
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    if (data.length == 0) return info;
    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![root isKindOfClass:NSDictionary.class]) return info;
    NSDictionary *dict = (NSDictionary *)root;
    info.available = YES;

    NSMutableArray<MGThunderboltPortInfo *> *tb = [NSMutableArray array];
    id tbs = dict[@"SPThunderboltDataType"];
    if ([tbs isKindOfClass:NSArray.class]) {
        int autoIdx = 0;
        for (id busObj in (NSArray *)tbs) {
            if (![busObj isKindOfClass:NSDictionary.class]) continue;
            NSDictionary *bus = (NSDictionary *)busObj;
            id tag = bus[@"receptacle_1_tag"];
            NSArray *tags = nil;
            if ([tag isKindOfClass:NSDictionary.class]) tags = @[tag];
            else if ([tag isKindOfClass:NSArray.class]) tags = (NSArray *)tag;
            if (!tags.count) {
                autoIdx++;
                MGThunderboltPortInfo *p = [[MGThunderboltPortInfo alloc] init];
                p.name = [NSString stringWithFormat:@"雷电口 %d", autoIdx];
                p.receptacleID = @"";
                p.speed = @"";
                p.status = @"无连接";
                p.connected = NO;
                [tb addObject:p];
                continue;
            }
            for (id t in tags) {
                if (![t isKindOfClass:NSDictionary.class]) continue;
                NSDictionary *td = (NSDictionary *)t;
                autoIdx++;
                MGThunderboltPortInfo *p = [[MGThunderboltPortInfo alloc] init];
                NSString *rid = [td[@"receptacle_id_key"] isKindOfClass:NSString.class] ? td[@"receptacle_id_key"] : @"";
                p.receptacleID = rid;
                p.name = rid.length ? [NSString stringWithFormat:@"雷电口 %@", rid]
                                    : [NSString stringWithFormat:@"雷电口 %d", autoIdx];
                p.speed = [td[@"current_speed_key"] isKindOfClass:NSString.class] ? td[@"current_speed_key"] : @"";
                NSString *st = [td[@"receptacle_status_key"] isKindOfClass:NSString.class] ? td[@"receptacle_status_key"] : @"";
                p.connected = !([st containsString:@"no_device"] || st.length == 0);
                p.status = p.connected ? @"已连接" : @"未连接设备";
                [tb addObject:p];
            }
        }
    }
    info.thunderboltPorts = [tb copy];

    NSMutableArray<MGUSBDeviceInfo *> *devs = [NSMutableArray array];
    id usbs = dict[@"SPUSBDataType"];
    if ([usbs isKindOfClass:NSArray.class]) {
        mg_walk_usb((NSArray *)usbs, 0, devs);
    }
    info.usbDevices = [devs copy];
    NSMutableArray<NSString *> *hubs = [NSMutableArray array];
    for (MGUSBDeviceInfo *d in devs) {
        if (d.isHub) {
            info.usbHubCount++;
            if (![hubs containsObject:d.name]) [hubs addObject:d.name];
        }
    }
    info.docksSummary = [hubs componentsJoinedByString:@" + "];

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"HH:mm:ss";
    info.updatedText = [df stringFromDate:[NSDate date]];
    return info;
}

#pragma mark - Fixtures

+ (MGPowerPortInfo *)fixturePortIndex:(NSInteger)idx name:(NSString *)name {
    MGPowerPortInfo *p = [[MGPowerPortInfo alloc] init];
    p.portIndex = idx;
    p.name = name;
    p.fetStatus = idx == 1 ? 130 : 140;
    p.pdPowerW = idx == 1 ? 15.0 : 7.5;
    p.vconnW = idx == 1 ? 0.075 : 0.090;
    p.watts = idx == 1 ? 0.148 : 3.738;
    p.configuredVoltageV = 5.0;
    p.configuredCurrentA = idx == 1 ? 3.0 : 1.5;
    p.currentA = idx == 1 ? 0.029 : 0.728;
    p.role = MGPowerRoleSource;
    p.externalConnected = NO;
    p.rawPowerRole = 1;
    p.roleText = @"Source";
    return p;
}

+ (void)fillCommonAdapter:(MGPowerSourceInfo *)info {
    info.available = YES;
    info.adapterWatts = 70;
    info.adapterMaxWatts = 70;
    info.adapterDesc = @"pd charger";
    info.adapterFamilyCode = -536854518;
    info.negotiatedVoltageV = 20.0;
    info.negotiatedCurrentA = 3.49;
    info.pdMenuVoltages = @[@5, @9, @12, @15, @20];
    info.systemPowerInW = 12.69;
    info.systemVoltageV = 19.873;
    info.systemCurrentA = 0.589;
    info.systemLoadW = 12.69;
    info.batteryPowerW = 0;
    info.totalPwrRoleSwapCount = 0;
    info.totalPwrRoleSwapFailCount = 0;
    info.totalDataRoleSwapCount = 0;
    info.totalFetEnableFailCount = 0;
    info.totalHvRecoveryCount = 0;
    info.totalHardResetCount = 0;
    info.totalShortDetectCount = 0;
}

+ (MGPowerSourceInfo *)fixtureNormal {
    MGPowerSourceInfo *info = [[MGPowerSourceInfo alloc] init];
    [self fillCommonAdapter:info];
    MGPowerPortInfo *p1 = [self fixturePortIndex:1 name:@"USB-C @1"];
    MGPowerPortInfo *p2 = [self fixturePortIndex:2 name:@"USB-C @2"];
    MGPowerPortInfo *p3 = [[MGPowerPortInfo alloc] init];
    p3.portIndex = 3;
    p3.name = @"电源口";
    p3.maxPowerW = 69.8;
    p3.npdos = 5;
    p3.fetStatus = 140;
    p3.role = MGPowerRoleSink;
    p3.externalConnected = YES;
    p3.rawPowerRole = 0;
    p3.roleText = @"Sink";
    p3.watts = NAN;
    info.ports = @[p1, p2, p3];
    info.roleSummary = @"Source / Source / Sink";
    info.reversePorts = @[];
    info.reversePowerActive = NO;
    info.reverseSignature = @"";
    info.protectionAbnormal = NO;
    return info;
}

+ (MGPowerSourceInfo *)fixtureReversePower {
    MGPowerSourceInfo *info = [self fixtureNormal];
    MGPowerPortInfo *p2 = info.ports[1];
    p2.role = MGPowerRoleSource;
    p2.roleText = @"Source";
    p2.externalConnected = YES;
    p2.reversePower = YES;
    info.reversePowerActive = YES;
    info.reversePorts = @[p2];
    info.reverseSignature = @"2";
    return info;
}

@end
