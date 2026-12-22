//
//  MGBluetooth.m
//  MonitorGent
//

#import "MGBluetooth.h"
#import <IOBluetooth/IOBluetooth.h>
#import <objc/message.h>
#import "MGBLEBattery.h"

@implementation MGBluetoothDevice
@end

@implementation MGBluetoothMonitor {
    NSArray<MGBluetoothDevice *> *_devices;
    MGBluetoothState _state;
    NSInteger _pairedCount;
    BOOL _started;
    BOOL _loaded;
    NSTimer *_timer;
    NSMutableSet<NSString *> *_lowAlerted;   // 本轮低电量已提醒过的设备（地址）
    NSString *_deviceSignature;              // 设备列表+电量签名，避免无变化时每 5 秒刷 UI
}

+ (instancetype)shared {
    static MGBluetoothMonitor *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[MGBluetoothMonitor alloc] init]; });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _devices = @[];
        _state = MGBluetoothStateUnknown;
        _pairedCount = 0;
        _lowAlerted = [NSMutableSet set];
    }
    return self;
}

- (MGBluetoothState)state { return _state; }
- (NSArray<MGBluetoothDevice *> *)devices { return _devices; }
- (NSInteger)pairedCount { return _pairedCount; }
- (BOOL)loaded { return _loaded; }

- (void)start {
    if (_started) { [self refreshNow]; return; }
    _started = YES;
    MGBLEBatteryMonitor *ble = [MGBLEBatteryMonitor shared];
    __weak typeof(self) weakSelf = self;
    ble.onBatteryChange = ^{
        // CoreBluetooth 通知或读取回来值变化：立即刷新设备列表并通知 UI，不等 5 秒轮询
        MGBluetoothMonitor *s2 = weakSelf;
        if (!s2) return;
        if ([NSThread isMainThread]) [s2 refreshNow];
        else dispatch_async(dispatch_get_main_queue(), ^{ [s2 refreshNow]; });
    };
    // 新设备连上/断开时系统会发通知：立即刷新，不等定时器
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    [nc addObserver:self selector:@selector(bluetoothConnectionChanged:)
               name:kIOBluetoothDeviceNotificationNameConnected object:nil];
    [nc addObserver:self selector:@selector(bluetoothConnectionChanged:)
               name:kIOBluetoothDeviceNotificationNameDisconnected object:nil];
    [ble start];
    [self refreshNow];
    // 2 秒兜底轮询：只读本地已配对/连接列表，开销很小；新设备与电量变化由通知/回调即时触发
    _timer = [NSTimer scheduledTimerWithTimeInterval:2.0 repeats:YES block:^(NSTimer *t) {
        [weakSelf refreshNow];
    }];
}

- (void)bluetoothConnectionChanged:(NSNotification *)note {
    // 通知到达时 isConnected / 电量字段可能还没写完，稍等 0.25 秒再读
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.25 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [weakSelf refreshNow];
    });
}

#pragma mark - 名称/图标

static NSString *MGBTCleanName(NSString *raw);

static NSString *MGBTNormalizeName(NSString *raw) {
    NSString *s = MGBTCleanName(raw);
    return s.length ? s.lowercaseString : @"";
}

static NSString *MGBTCleanName(NSString *raw) {
    if (!raw.length) return nil;
    NSString *s = [raw stringByReplacingOccurrencesOfString:@"\u200b" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"\u200c" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"\u200d" withString:@""];
    s = [s stringByReplacingOccurrencesOfString:@"\ufeff" withString:@""];
    s = [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return s.length ? s : nil;
}

static void MGBTClassify(NSString *name, unsigned int coD, NSString **outKind, NSString **outSymbol) {
    NSString *low = name.lowercaseString ?: @"";
    NSString *kind = @"蓝牙设备", *sym = @"dot.radiowaves.left.and.right";
    if ([low containsString:@"airpods"] || [low containsString:@"耳机"] ||
        [low containsString:@"headphone"] || [low containsString:@"earbud"] ||
        [low containsString:@"buds"] || [low containsString:@"headset"] || [low containsString:@"🎧"]) {
        kind = @"耳机"; sym = @"headphones";
    } else if ([low containsString:@"键盘"] || [low containsString:@"keyboard"]) {
        kind = @"键盘"; sym = @"keyboard";
    } else if ([low containsString:@"鼠标"] || [low containsString:@"mouse"] ||
               [low containsString:@"trackpad"] || [low containsString:@"触控板"]) {
        kind = @"鼠标"; sym = @"magicmouse";
    } else if ([low containsString:@"音箱"] || [low containsString:@"speaker"] ||
               [low containsString:@"sound"]) {
        kind = @"音箱"; sym = @"hifispeaker";
    } else if ([low containsString:@"ipad"] || [low containsString:@"iphone"] ||
               [low containsString:@"手机"]) {
        kind = @"平板/手机"; sym = @"ipad";
    } else if ([low containsString:@"watch"] || [low containsString:@"手表"]) {
        kind = @"手表"; sym = @"applewatch";
    } else if ([low containsString:@"controller"] || [low containsString:@"手柄"]) {
        kind = @"手柄"; sym = @"gamecontroller";
    } else {
        unsigned major = (coD >> 8) & 0x1F;
        if (major == 0x04) { kind = @"音频设备"; sym = @"headphones"; }
        else if (major == 0x05) { kind = @"外设"; sym = @"keyboard"; }
        else if (major == 0x01) { kind = @"电脑"; sym = @"laptopcomputer"; }
        else if (major == 0x02) { kind = @"手机"; sym = @"iphone"; }
    }
    if (outKind) *outKind = kind;
    if (outSymbol) *outSymbol = sym;
}

static int MGBTReadInt(id dev, NSString *selectorName) {
    SEL sel = NSSelectorFromString(selectorName);
    if (![dev respondsToSelector:sel]) return -1;
    int v = ((int (*)(id, SEL))objc_msgSend)(dev, sel);
    return (v > 0 && v <= 100) ? v : -1;
}

#pragma mark - 刷新

static void MGBTLog(NSString *fmt, ...) {
    if (!getenv("MG_BT_DEBUG")) return;
    va_list ap; va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], msg];
    FILE *fp = fopen("/tmp/mgbt-debug.log", "a");
    if (fp) { fputs(line.UTF8String, fp); fclose(fp); }
}

- (void)refreshNow {
    [self refreshDevicesWithForcedBleRead:NO];
}

- (void)refreshNowForceBattery {
    [self refreshDevicesWithForcedBleRead:YES];
}

- (void)refreshDevicesWithForcedBleRead:(BOOL)forceBleRead {
    @try {
    MGBLEBatteryMonitor *ble = [MGBLEBatteryMonitor shared];
    if (forceBleRead) [ble refreshNowForceRead:YES];
    else [ble refreshNow];
    IOBluetoothHostController *hc = [IOBluetoothHostController defaultController];
    MGBluetoothState st;
    if (!hc) {
        st = MGBluetoothStateNoController;
    } else {
        st = ([hc powerState] == kBluetoothHCIPowerStateON) ? MGBluetoothStateOn : MGBluetoothStateOff;
    }

    NSArray<IOBluetoothDevice *> *paired = nil;
    if (st == MGBluetoothStateOn) {
        paired = [IOBluetoothDevice pairedDevices] ?: @[];
    }
    MGBTLog(@"refresh hc=%p state=%ld paired=%lu", hc, (long)st, (unsigned long)paired.count);

    NSMutableArray<MGBluetoothDevice *> *connected = [NSMutableArray array];
    for (IOBluetoothDevice *d in paired) {
        if (![d isConnected]) continue;
        NSString *name = MGBTCleanName(d.name) ?: (d.addressString ?: @"未知设备");
        MGBluetoothDevice *item = [[MGBluetoothDevice alloc] init];
        item.name = name;
        item.address = d.addressString ?: @"";
        item.connected = YES;
        unsigned int coD = (unsigned int)d.classOfDevice;
        NSString *kind = nil, *sym = nil;
        MGBTClassify(name, coD, &kind, &sym);
        item.kind = kind;
        item.symbol = sym;
        item.batteryCombined = MGBTReadInt(d, @"batteryPercentCombined");
        item.batteryLeft = MGBTReadInt(d, @"batteryPercentLeft");
        item.batteryRight = MGBTReadInt(d, @"batteryPercentRight");
        item.batteryCase = MGBTReadInt(d, @"batteryPercentCase");
        int single = MGBTReadInt(d, @"batteryPercentSingle");
        if (item.batteryCombined < 0 && single > 0) item.batteryCombined = single;
        // 普通 BLE 外设（鼠标/键盘等）不走 IOBluetooth 的 batteryPercent*，
        // 改由 CoreBluetooth 读取 GATT Battery Service(0x180F)/Level(0x2A19)
        if (item.batteryCombined < 0 && item.batteryLeft < 0 && item.batteryRight < 0 && item.batteryCase < 0) {
            int blePct = [ble batteryPercentForName:name];
            if (blePct >= 0) item.batteryCombined = blePct;
        }
        [connected addObject:item];
    }
    // 补充系统里已连接、但不在 IOBluetooth 已配对列表中的纯 BLE 外设
    // （比如只走 BLE GATT 的键盘/鼠标/耳机）：只要带 Battery Service 就能显示出来
    NSMutableSet<NSString *> *seenNames = [NSMutableSet set];
    for (MGBluetoothDevice *it in connected) {
        NSString *n = MGBTNormalizeName(it.name);
        if (n.length) [seenNames addObject:n];
    }
    for (NSDictionary<NSString *, id> *bd in [ble connectedPeripheralsSnapshot]) {
        NSString *pid = [bd[@"id"] isKindOfClass:[NSString class]] ? bd[@"id"] : @"";
        if (!pid.length) continue;
        NSString *rawName = [bd[@"name"] isKindOfClass:[NSString class]] ? bd[@"name"] : @"";
        NSString *clean = MGBTCleanName(rawName);
        NSString *norm = MGBTNormalizeName(clean ?: @"");
        if (norm.length && [seenNames containsObject:norm]) continue;   // 已由 IOBluetooth 列出
        MGBluetoothDevice *item = [[MGBluetoothDevice alloc] init];
        item.name = clean.length ? clean : @"未命名蓝牙设备";
        item.address = [@"BLE:" stringByAppendingString:pid];
        item.connected = YES;
        NSString *kind = nil, *sym = nil;
        MGBTClassify(item.name, 0, &kind, &sym);
        item.kind = kind;
        item.symbol = sym;
        int pct = [bd[@"percent"] isKindOfClass:[NSNumber class]] ? [bd[@"percent"] intValue] : -1;
        item.batteryCombined = (pct >= 0 && pct <= 100) ? pct : -1;
        item.batteryLeft = -1;
        item.batteryRight = -1;
        item.batteryCase = -1;
        if (norm.length) [seenNames addObject:norm];
        [connected addObject:item];
    }
    [connected sortUsingComparator:^NSComparisonResult(MGBluetoothDevice *a, MGBluetoothDevice *b) {
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];

    _state = st;
    _pairedCount = (NSInteger)paired.count;
    _devices = [connected copy];

    // 生成轻量签名：只有状态 / 设备 / 电量真的变了才回调，避免每 5 秒无意义重绘
    NSMutableString *sig = [NSMutableString stringWithFormat:@"%ld|%ld", (long)st, (long)paired.count];
    for (MGBluetoothDevice *d in connected) {
        [sig appendFormat:@"|%@:%d,%d,%d,%d:%d", d.address ?: d.name ?: @"",
            d.connected, d.batteryCombined, d.batteryLeft, d.batteryRight, d.batteryCase];
    }
    BOOL changed = !_loaded || ![_deviceSignature isEqualToString:sig];
    _deviceSignature = [sig copy];
    _loaded = YES;
    [self evaluateLowBattery:connected];
    MGBTLog(@"done state=%ld connected=%lu changed=%d", (long)_state,
            (unsigned long)_devices.count, changed);
    if (changed) {
        void (^cb)(void) = self.onDevicesChanged;
        if (cb) {
            if ([NSThread isMainThread]) cb();
            else dispatch_async(dispatch_get_main_queue(), cb);
        }
    }
    } @catch (NSException *ex) {
        MGBTLog(@"exception %@", ex);
        _state = MGBluetoothStateUnknown;
        _loaded = YES;
    }
}


#pragma mark - 低电量提醒

static NSString *const kMGBTLowBatteryEnabledKey = @"MGBTLowBatteryAlertsEnabled";
static NSString *const kMGBTLowBatteryThresholdKey = @"MGBTLowBatteryAlertThreshold";
static const int kMGBTLowBatteryDefaultThreshold = 20;
static const int kMGBTLowBatteryRearmDelta = 5;

+ (BOOL)lowBatteryAlertsEnabled {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (![d objectForKey:kMGBTLowBatteryEnabledKey]) return YES;
    return [d boolForKey:kMGBTLowBatteryEnabledKey];
}

+ (int)lowBatteryThreshold {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    if (![d objectForKey:kMGBTLowBatteryThresholdKey]) return kMGBTLowBatteryDefaultThreshold;
    int v = (int)[d integerForKey:kMGBTLowBatteryThresholdKey];
    return (v >= 1 && v <= 99) ? v : kMGBTLowBatteryDefaultThreshold;
}

+ (void)setLowBatteryAlertsEnabled:(BOOL)on {
    [[NSUserDefaults standardUserDefaults] setBool:on forKey:kMGBTLowBatteryEnabledKey];
}

+ (void)setLowBatteryThreshold:(int)pct {
    if (pct < 1) pct = 1;
    if (pct > 99) pct = 99;
    [[NSUserDefaults standardUserDefaults] setInteger:pct forKey:kMGBTLowBatteryThresholdKey];
}

- (void)reloadLowBatterySettings {
    [_lowAlerted removeAllObjects];
    [self evaluateLowBattery:_devices];
}

- (void)evaluateLowBattery:(NSArray<MGBluetoothDevice *> *)devices {
    if (![MGBluetoothMonitor lowBatteryAlertsEnabled]) return;
    const int threshold = [MGBluetoothMonitor lowBatteryThreshold];
    const int rearm = MIN(99, threshold + kMGBTLowBatteryRearmDelta);
    NSMutableSet<NSString *> *present = [NSMutableSet set];
    for (MGBluetoothDevice *d in devices) {
        NSString *key = d.address.length ? d.address : (d.name ?: @"");
        if (!key.length) continue;
        [present addObject:key];

        NSMutableArray<NSString *> *lowParts = [NSMutableArray array];
        NSMutableArray<NSNumber *> *allPcts = [NSMutableArray array];
        if (d.batteryLeft > 0) {
            [allPcts addObject:@(d.batteryLeft)];
            if (d.batteryLeft <= threshold)
                [lowParts addObject:[NSString stringWithFormat:@"左 %d%%", d.batteryLeft]];
        }
        if (d.batteryRight > 0) {
            [allPcts addObject:@(d.batteryRight)];
            if (d.batteryRight <= threshold)
                [lowParts addObject:[NSString stringWithFormat:@"右 %d%%", d.batteryRight]];
        }
        if (d.batteryCase > 0) {
            [allPcts addObject:@(d.batteryCase)];
            if (d.batteryCase <= threshold)
                [lowParts addObject:[NSString stringWithFormat:@"仓 %d%%", d.batteryCase]];
        }
        if (!allPcts.count && d.batteryCombined > 0) {
            [allPcts addObject:@(d.batteryCombined)];
            if (d.batteryCombined <= threshold)
                [lowParts addObject:[NSString stringWithFormat:@"电量仅剩 %d%%", d.batteryCombined]];
        }

        if (lowParts.count) {
            void (^cb)(MGBluetoothDevice *, NSString *, int) = self.onLowBatteryAlert;
            if (!cb) continue;   // 还没有接 UI（如采样器先启动）时不要提前记成已提醒
            if ([_lowAlerted containsObject:key]) continue;
            [_lowAlerted addObject:key];
            int minPct = 100;
            for (NSNumber *n in allPcts) minPct = MIN(minPct, n.intValue);
            NSString *detail;
            if (lowParts.count == 1) {
                NSString *p = lowParts[0];
                detail = [p hasPrefix:@"电量"] ? [p stringByAppendingString:@"，请及时充电"]
                                               : [NSString stringWithFormat:@"%@ 电量偏低，请及时充电", p];
            } else {
                detail = [NSString stringWithFormat:@"%@ 电量偏低，请及时充电",
                          [lowParts componentsJoinedByString:@" · "]];
            }
            MGBTLog(@"low battery %@: %@", d.name, detail);
            MGBluetoothDevice *copy = [[MGBluetoothDevice alloc] init];
            copy.name = d.name; copy.address = d.address; copy.kind = d.kind;
            copy.symbol = d.symbol; copy.connected = d.connected;
            copy.batteryCombined = d.batteryCombined; copy.batteryLeft = d.batteryLeft;
            copy.batteryRight = d.batteryRight; copy.batteryCase = d.batteryCase;
            if ([NSThread isMainThread]) cb(copy, detail, minPct);
            else dispatch_async(dispatch_get_main_queue(), ^{ cb(copy, detail, minPct); });
        } else if (allPcts.count) {
            int minPct = 100;
            for (NSNumber *n in allPcts) minPct = MIN(minPct, n.intValue);
            if (minPct > rearm) [_lowAlerted removeObject:key];
        }
    }
    // 已断开的设备移出布防表：下次重新连上若仍低电量会再次提醒
    for (NSString *key in _lowAlerted.allObjects) {
        if (![present containsObject:key]) [_lowAlerted removeObject:key];
    }
}

@end
