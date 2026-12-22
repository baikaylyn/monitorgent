//
//  MGBLEBattery.m
//  MonitorGent
//

#import "MGBLEBattery.h"
#import <CoreBluetooth/CoreBluetooth.h>

static CBUUID *MGBLBatteryServiceUUID(void) { return [CBUUID UUIDWithString:@"180F"]; }
static CBUUID *MGBLBatteryLevelUUID(void) { return [CBUUID UUIDWithString:@"2A19"]; }

// 电池服务规范要求电量变化时发通知（已经订阅）；但不少外设通知不积极或只在连接/读取时给值。
// 30 秒兜底重读一次：对 1 字节 GATT read 来说功耗可忽略，又不会像秒级轮询那样频繁唤醒外设。
static const NSTimeInterval kMGBLReReadInterval = 30.0;

static NSString *MGBLNormalizeName(NSString *raw) {
    if (!raw.length) return @"";
    NSMutableString *s = [raw mutableCopy];
    for (NSString *z in @[@"\u200b", @"\u200c", @"\u200d", @"\ufeff"]) {
        [s replaceOccurrencesOfString:z withString:@"" options:0 range:NSMakeRange(0, s.length)];
    }
    return [[s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
}

static void MGBLLog(NSString *fmt, ...) {
    if (!getenv("MG_BT_DEBUG")) return;
    va_list ap; va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    NSString *line = [NSString stringWithFormat:@"%@ [BLE] %@\n", [NSDate date], msg];
    FILE *fp = fopen("/tmp/mgbt-debug.log", "a");
    if (fp) { fputs(line.UTF8String, fp); fclose(fp); }
}

@interface MGBLEBatteryMonitor () <CBCentralManagerDelegate, CBPeripheralDelegate>
@end

@implementation MGBLEBatteryMonitor {
    CBCentralManager *_central;
    NSMutableDictionary<NSString *, CBPeripheral *> *_peripherals;   // identifier -> peripheral
    NSMutableDictionary<NSString *, NSNumber *> *_connectStarted;    // identifier -> 发起连接的时间
    NSMutableDictionary<NSString *, NSNumber *> *_lastRead;          // identifier -> 最近一次读取时间
    NSMutableDictionary<NSString *, NSNumber *> *_percentByName;     // 归一化设备名 -> 电量
    NSMutableDictionary<NSString *, NSString *> *_nameByID;          // identifier -> 归一化设备名
    BOOL _started;
    BOOL _wasPoweredOn;
}

+ (instancetype)shared {
    static MGBLEBatteryMonitor *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[MGBLEBatteryMonitor alloc] init]; });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _peripherals = [NSMutableDictionary dictionary];
        _connectStarted = [NSMutableDictionary dictionary];
        _lastRead = [NSMutableDictionary dictionary];
        _percentByName = [NSMutableDictionary dictionary];
        _nameByID = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)dealloc {
    if (_central) {
        _central.delegate = nil;
        [_central stopScan];
    }
}

- (void)start {
    if (_started) { [self refreshNow]; return; }
    _started = YES;
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self start]; });
        return;
    }
    _central = [[CBCentralManager alloc] initWithDelegate:self queue:dispatch_get_main_queue()];
}

- (void)refreshNow {
    if (!_started) { [self start]; return; }
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self refreshNow]; });
        return;
    }
    [self refreshNowForceRead:NO];
}

- (void)refreshNowForceRead:(BOOL)forceRead {
    if (!_started) { [self start]; return; }
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self refreshNowForceRead:forceRead]; });
        return;
    }
    if (!_central || _central.state != CBManagerStatePoweredOn) return;

    NSArray<CBPeripheral *> *ps = [_central retrieveConnectedPeripheralsWithServices:@[MGBLBatteryServiceUUID()]] ?: @[];
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    NSMutableSet<NSString *> *present = [NSMutableSet set];
    for (CBPeripheral *p in ps) {
        NSString *pid = p.identifier.UUIDString;
        if (!pid.length) continue;
        [present addObject:pid];
        NSString *norm = MGBLNormalizeName(p.name);
        if (norm.length) {
            @synchronized (_nameByID) { _nameByID[pid] = norm; }
        }
        CBPeripheral *existing = _peripherals[pid];
        if (p.state == CBPeripheralStateConnected) {
            // 系统已连接时也要挂上 delegate，否则收不到 read 回调与通知；
            // 对象可能是系统重建过的新实例，直接按当前对象重新读取。
            p.delegate = self;
            _peripherals[pid] = p;
            [_connectStarted removeObjectForKey:pid];
            NSNumber *lr = _lastRead[pid];
            if (existing != p || forceRead || !lr || now - lr.doubleValue > kMGBLReReadInterval) {
                [self readBatteryFromPeripheral:p];
            }
            continue;
        }
        // 连接请求挂起超过 20 秒视为失败，取消后重试
        NSNumber *tried = _connectStarted[pid];
        if (tried && now - tried.doubleValue < 20.0) continue;
        p.delegate = self;
        _peripherals[pid] = p;
        _connectStarted[pid] = @(now);
        MGBLLog(@"connect %@ (%@) state=%ld", p.name, pid, (long)p.state);
        [_central connectPeripheral:p options:nil];
    }

    // 已不在系统已连接列表中的外设：清理旧电量，避免拔掉后仍显示旧值
    NSArray<NSString *> *known = _peripherals.allKeys;
    for (NSString *pid in known) {
        if ([present containsObject:pid]) continue;
        CBPeripheral *p = _peripherals[pid];
        p.delegate = nil;
        if (p.state == CBPeripheralStateConnected || p.state == CBPeripheralStateConnecting) {
            [_central cancelPeripheralConnection:p];
        }
        NSString *norm = nil;
        @synchronized (_nameByID) { norm = _nameByID[pid]; }
        if (norm.length) {
            @synchronized (_percentByName) { [_percentByName removeObjectForKey:norm]; }
        }
        [_peripherals removeObjectForKey:pid];
        [_connectStarted removeObjectForKey:pid];
        [_lastRead removeObjectForKey:pid];
        @synchronized (_nameByID) { [_nameByID removeObjectForKey:pid]; }
    }
}

- (NSArray<NSDictionary<NSString *, id> *> *)connectedPeripheralsSnapshot {
    NSMutableArray<NSDictionary<NSString *, id> *> *out = [NSMutableArray array];
    NSDictionary<NSString *, CBPeripheral *> *snapshot = nil;
    @synchronized (_peripherals) { snapshot = [_peripherals copy]; }
    for (NSString *pid in snapshot) {
        CBPeripheral *p = snapshot[pid];
        NSString *name = p.name ?: @"";
        NSString *norm = MGBLNormalizeName(name);
        int pct = -1;
        if (norm.length) {
            @synchronized (_percentByName) {
                NSNumber *n = _percentByName[norm];
                if (n) pct = n.intValue;
            }
        }
        [out addObject:@{@"id": pid ?: @"", @"name": name, @"percent": @(pct)}];
    }
    return out;
}

- (int)batteryPercentForName:(NSString *)name {
    NSString *norm = MGBLNormalizeName(name);
    if (!norm.length) return -1;
    int v = -1;
    @synchronized (_percentByName) {
        NSNumber *n = _percentByName[norm];
        if (n) v = n.intValue;
    }
    return v;
}

- (void)readBatteryFromPeripheral:(CBPeripheral *)p {
    if (!p.services.count) {
        [p discoverServices:@[MGBLBatteryServiceUUID()]];
        return;
    }
    for (CBService *s in p.services) {
        if (![s.UUID isEqual:MGBLBatteryServiceUUID()]) continue;
        if (!s.characteristics.count) {
            [p discoverCharacteristics:@[MGBLBatteryLevelUUID()] forService:s];
            continue;
        }
        for (CBCharacteristic *c in s.characteristics) {
            if (![c.UUID isEqual:MGBLBatteryLevelUUID()]) continue;
            if (c.value.length) { [self recordValue:c.value forPeripheral:p]; }
            [p readValueForCharacteristic:c];
        }
    }
}

- (void)recordValue:(NSData *)value forPeripheral:(CBPeripheral *)p {
    if (value.length < 1) return;
    const uint8_t *bytes = value.bytes;
    int pct = bytes[0];
    if (pct < 0 || pct > 100) return;
    NSString *pid = p.identifier.UUIDString;
    NSString *norm = MGBLNormalizeName(p.name);
    if (!norm.length || !pid.length) return;
    @synchronized (_nameByID) { _nameByID[pid] = norm; }
    BOOL changed = NO;
    @synchronized (_percentByName) {
        NSNumber *old = _percentByName[norm];
        changed = (old == nil || old.intValue != pct);
        _percentByName[norm] = @(pct);
    }
    _lastRead[pid] = @([NSDate timeIntervalSinceReferenceDate]);
    MGBLLog(@"battery %@ (%@) = %d%%%@", p.name, pid, pct, changed ? @" (changed)" : @"");
    if (changed) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_onBatteryChange) self->_onBatteryChange();
        });
    }
}

#pragma mark - CBCentralManagerDelegate

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    MGBLLog(@"central state=%ld", (long)central.state);
    BOOL on = (central.state == CBManagerStatePoweredOn);
    if (on && !_wasPoweredOn) {
        _wasPoweredOn = YES;
        [self refreshNow];
    } else if (!on) {
        _wasPoweredOn = NO;
        @synchronized (_percentByName) { [_percentByName removeAllObjects]; }
    }
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    MGBLLog(@"didConnect %@ state=%ld", peripheral.name, (long)peripheral.state);
    _connectStarted[peripheral.identifier.UUIDString] = @([NSDate timeIntervalSinceReferenceDate]);
    peripheral.delegate = self;
    [peripheral discoverServices:@[MGBLBatteryServiceUUID()]];
}

- (void)centralManager:(CBCentralManager *)central didFailToConnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    MGBLLog(@"didFailToConnect %@ err=%@", peripheral.name, error);
    [_connectStarted removeObjectForKey:peripheral.identifier.UUIDString];
}

- (void)centralManager:(CBCentralManager *)central didDisconnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    MGBLLog(@"didDisconnect %@ err=%@", peripheral.name, error);
    [_connectStarted removeObjectForKey:peripheral.identifier.UUIDString];
    [_lastRead removeObjectForKey:peripheral.identifier.UUIDString];
}

#pragma mark - CBPeripheralDelegate

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    MGBLLog(@"didDiscoverServices %@ err=%@ services=%@", peripheral.name, error, peripheral.services);
    for (CBService *s in peripheral.services) {
        if ([s.UUID isEqual:MGBLBatteryServiceUUID()]) {
            [peripheral discoverCharacteristics:@[MGBLBatteryLevelUUID()] forService:s];
        }
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service error:(NSError *)error {
    MGBLLog(@"didDiscoverCharacteristics %@ err=%@ chars=%@", peripheral.name, error, service.characteristics);
    for (CBCharacteristic *c in service.characteristics) {
        if (![c.UUID isEqual:MGBLBatteryLevelUUID()]) continue;
        if (c.properties & CBCharacteristicPropertyNotify) {
            [peripheral setNotifyValue:YES forCharacteristic:c];
        }
        if (c.properties & CBCharacteristicPropertyRead) {
            [peripheral readValueForCharacteristic:c];
        }
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    if (![characteristic.UUID isEqual:MGBLBatteryLevelUUID()]) return;
    if (error) { MGBLLog(@"read error %@ err=%@", peripheral.name, error); return; }
    [self recordValue:characteristic.value forPeripheral:peripheral];
}

@end