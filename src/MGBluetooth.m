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
    [[MGBLEBatteryMonitor shared] start];
    [self refreshNow];
    __weak typeof(self) weakSelf = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:5.0 repeats:YES block:^(NSTimer *t) {
        [weakSelf refreshNow];
    }];
}

#pragma mark - 名称/图标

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
    @try {
    MGBLEBatteryMonitor *ble = [MGBLEBatteryMonitor shared];
    [ble refreshNow];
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
    [connected sortUsingComparator:^NSComparisonResult(MGBluetoothDevice *a, MGBluetoothDevice *b) {
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];

    _state = st;
    _pairedCount = (NSInteger)paired.count;
    _devices = [connected copy];
    _loaded = YES;
    MGBTLog(@"done state=%ld connected=%lu", (long)_state, (unsigned long)_devices.count);
    } @catch (NSException *ex) {
        MGBTLog(@"exception %@", ex);
        _state = MGBluetoothStateUnknown;
        _loaded = YES;
    }
}

@end
