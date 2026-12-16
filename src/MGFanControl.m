//
//  MGFanControl.m
//  MonitorGent
//
//  风扇调速逻辑层。设计上是「三档落地」的第一档：所有能离线算的都算完、能测的都测完，
//  真正写 SMC 的执行层留空，等有风扇的机器接进来再补。
//

#import "MGFanControl.h"
#import <math.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

static NSString *const kMGFanModeKey        = @"MGFanMode";
static NSString *const kMGFanManualPctKey   = @"MGFanManualPercent";
static NSString *const kMGFanExperimentKey  = @"MGFanExperimental";
static NSString *const kMGFanCurveKey       = @"MGFanCurvePoints";

@interface MGFanControl () {
    BOOL _executorAvailable;
    BOOL _lastSentValid;
    MGFanMode _lastSentMode;
    BOOL _installing;
    NSTimeInterval _lastHeartbeatAt;
    double _targetRPM;

    // 温控曲线（5 点，移植自朋友的 feat/fan-control）
    MGFanCurvePoint _curve[kMGFanCurvePoints];

    // 热惯性 EMA + 降温滞回（朋友方案）
    BOOL _hasSmoothedTemp;
    double _smoothedTemp;
    double _controlTemp;
    NSTimeInterval _lastTempSampleAt;
    NSTimeInterval _coolDownSince;
    NSInteger _highPeakStreak;

    // 转速缓升缓降
    NSTimeInterval _lastRampAt;
    BOOL _hasWrittenRPM;
    double _lastWrittenRPM;
}
@property (nonatomic, copy, nullable) NSString *lastEventText;
@property (nonatomic, readwrite, nullable, copy) NSString *lastExecutorError;
@property (nonatomic) BOOL dustActive;
@property (nonatomic) MGFanMode dustPreviousMode;
@end

@implementation MGFanControl

+ (instancetype)shared {
    static MGFanControl *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[MGFanControl alloc] init]; });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        _mode = (MGFanMode)[d integerForKey:kMGFanModeKey];
        _manualPercent = [d objectForKey:kMGFanManualPctKey] ? [d doubleForKey:kMGFanManualPctKey] : 50.0;
        if (_manualPercent < 0 || _manualPercent > 100) _manualPercent = 50.0;
        _smoothedTemp = NAN;
        _controlTemp = NAN;
        [self loadCurveFromDefaults];
    }
    return self;
}

static const MGFanCurvePoint kMGFanPresetTable[MGFanPresetCount][kMGFanCurvePoints] = {
    // 静音
    { {45, 0},  {62, 20}, {76, 50}, {88, 85},  {95, 100} },
    // 均衡
    { {42, 0},  {56, 25}, {70, 55}, {82, 85},  {92, 100} },
    // 游戏散热
    { {40, 15}, {52, 40}, {65, 70}, {78, 95},  {86, 100} },
    // 激进
    { {38, 30}, {50, 60}, {62, 85}, {74, 100}, {84, 100} },
};

- (void)loadCurveFromDefaults {
    NSArray *arr = [[NSUserDefaults standardUserDefaults] arrayForKey:kMGFanCurveKey];
    if ([arr isKindOfClass:[NSArray class]] && arr.count == kMGFanCurvePoints) {
        BOOL valid = YES;
        MGFanCurvePoint tmp[kMGFanCurvePoints];
        for (NSInteger i = 0; i < kMGFanCurvePoints; i++) {
            NSDictionary *dict = arr[i];
            if (![dict isKindOfClass:[NSDictionary class]]) { valid = NO; break; }
            tmp[i].temp = [dict[@"t"] doubleValue];
            tmp[i].percent = [dict[@"p"] doubleValue];
            if (isnan(tmp[i].temp) || isnan(tmp[i].percent) ||
                tmp[i].temp < 25 || tmp[i].temp > 110 ||
                tmp[i].percent < 0 || tmp[i].percent > 100 ||
                (i > 0 && tmp[i].temp <= tmp[i - 1].temp)) { valid = NO; break; }
        }
        if (valid) {
            for (NSInteger i = 0; i < kMGFanCurvePoints; i++) _curve[i] = tmp[i];
            return;
        }
    }
    for (NSInteger i = 0; i < kMGFanCurvePoints; i++) {
        _curve[i] = kMGFanPresetTable[MGFanPresetBalanced][i];
    }
}

- (void)saveCurveToDefaults {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:kMGFanCurvePoints];
    for (NSInteger i = 0; i < kMGFanCurvePoints; i++) {
        [arr addObject:@{@"t": @(_curve[i].temp), @"p": @(_curve[i].percent)}];
    }
    [[NSUserDefaults standardUserDefaults] setObject:arr forKey:kMGFanCurveKey];
}

+ (NSArray<NSValue *> *)curveForPreset:(MGFanPreset)preset {
    MGFanPreset p = (preset >= 0 && preset < MGFanPresetCount) ? preset : MGFanPresetBalanced;
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:kMGFanCurvePoints];
    for (NSInteger i = 0; i < kMGFanCurvePoints; i++) {
        MGFanCurvePoint pt = kMGFanPresetTable[p][i];
        [arr addObject:[NSValue valueWithBytes:&pt objCType:@encode(MGFanCurvePoint)]];
    }
    return arr;
}

+ (NSString *)titleForPreset:(MGFanPreset)preset {
    switch (preset) {
        case MGFanPresetSilent:   return @"静音";
        case MGFanPresetBalanced: return @"均衡";
        case MGFanPresetCooling:  return @"游戏散热";
        case MGFanPresetTurbo:    return @"激进";
        default: return @"均衡";
    }
}

- (NSArray<NSValue *> *)curvePoints {
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:kMGFanCurvePoints];
    for (NSInteger i = 0; i < kMGFanCurvePoints; i++) {
        MGFanCurvePoint pt = _curve[i];
        [arr addObject:[NSValue valueWithBytes:&pt objCType:@encode(MGFanCurvePoint)]];
    }
    return arr;
}

- (MGFanCurvePoint)curvePointAtIndex:(NSInteger)index {
    if (index < 0 || index >= kMGFanCurvePoints) return (MGFanCurvePoint){50, 50};
    return _curve[index];
}

- (void)setCurvePoint:(MGFanCurvePoint)pt atIndex:(NSInteger)index commit:(BOOL)commit {
    if (index < 0 || index >= kMGFanCurvePoints) return;
    double loT = (index > 0) ? (_curve[index - 1].temp + 2.0) : 35.0;
    double hiT = (index < kMGFanCurvePoints - 1) ? (_curve[index + 1].temp - 2.0) : 100.0;
    _curve[index].temp = fmax(loT, fmin(hiT, round(pt.temp)));
    _curve[index].percent = fmax(0.0, fmin(100.0, round(pt.percent / 5.0) * 5.0));
    if (commit) {
        [self saveCurveToDefaults];
        if (_hasSmoothedTemp) {
            _controlTemp = _smoothedTemp;
            _coolDownSince = 0;
        }
        _lastSentValid = NO;
        if (self.onStateChanged) self.onStateChanged();
    }
}

- (double)curvePercentForTemperature:(double)temp {
    if (isnan(temp)) return 0;
    if (temp <= _curve[0].temp) return [MGFanControl clampPercent:_curve[0].percent];
    if (temp >= _curve[kMGFanCurvePoints - 1].temp) return [MGFanControl clampPercent:_curve[kMGFanCurvePoints - 1].percent];
    for (NSInteger i = 0; i < kMGFanCurvePoints - 1; i++) {
        MGFanCurvePoint a = _curve[i], b = _curve[i + 1];
        if (temp >= a.temp && temp <= b.temp) {
            double span = b.temp - a.temp;
            if (span <= 0.001) return [MGFanControl clampPercent:b.percent];
            double r = (temp - a.temp) / span;
            return [MGFanControl clampPercent:a.percent + (b.percent - a.percent) * r];
        }
    }
    return [MGFanControl clampPercent:_curve[kMGFanCurvePoints - 1].percent];
}

- (void)applyPreset:(MGFanPreset)preset {
    MGFanPreset p = (preset >= 0 && preset < MGFanPresetCount) ? preset : MGFanPresetBalanced;
    for (NSInteger i = 0; i < kMGFanCurvePoints; i++) _curve[i] = kMGFanPresetTable[p][i];
    [self saveCurveToDefaults];
    if (_hasSmoothedTemp) {
        _controlTemp = _smoothedTemp;
        _coolDownSince = 0;
    }
    _lastSentValid = NO;
    if (self.onStateChanged) self.onStateChanged();
}

- (NSInteger)matchedPresetIndex {
    for (NSInteger p = 0; p < MGFanPresetCount; p++) {
        BOOL match = YES;
        for (NSInteger i = 0; i < kMGFanCurvePoints; i++) {
            if (fabs(_curve[i].temp - kMGFanPresetTable[p][i].temp) > 0.5 ||
                fabs(_curve[i].percent - kMGFanPresetTable[p][i].percent) > 0.5) {
                match = NO;
                break;
            }
        }
        if (match) return p;
    }
    return -1;
}

- (double)socTemp {
    return _hasSmoothedTemp ? _smoothedTemp : NAN;
}

- (double)controlTemp {
    return _hasSmoothedTemp ? _controlTemp : NAN;
}

- (void)applyManualPercent:(double)percent {
    self.manualPercent = percent;
    _lastSentValid = NO;
    if (self.onStateChanged) self.onStateChanged();
}

static NSString *const kMGFanHelperSocket = @"/var/run/com.wilkins.monitorgent.fanhelper.sock";

- (BOOL)executorAvailable { return _executorAvailable; }

- (void)setExecutorAvailableInternal:(BOOL)available error:(nullable NSString *)err {
    BOOL changed = (_executorAvailable != available) ||
                   !((_lastExecutorError == err) || [_lastExecutorError isEqualToString:err]);
    _executorAvailable = available;
    if (changed) {
        self.lastExecutorError = err;
        if ([NSThread isMainThread] && self.onStateChanged) self.onStateChanged();
    }
}

#pragma mark - 执行层：Unix Socket（辅助程序是朋友提交的看门狗实现）

+ (NSString *)helperInstallPath {
    return @"/Library/PrivilegedHelperTools/com.wilkins.monitorgent.fanhelper";
}
+ (NSString *)helperPlistPath {
    return @"/Library/LaunchDaemons/com.wilkins.monitorgent.fanhelper.plist";
}

/// 发一条 JSON 给 root 看门狗助手（一行一条，读回一行 JSON）。失败返回 nil。
- (nullable NSDictionary *)sendHelperJSON:(NSDictionary *)req errorOut:(NSString *_Nullable *_Nullable)errOut {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) { if (errOut) *errOut = @"无法创建套接字"; return nil; }

    struct timeval tv = { .tv_sec = 2, .tv_usec = 0 };
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));

    struct sockaddr_un addr = {0};
    addr.sun_family = AF_UNIX;
    strncpy(addr.sun_path, kMGFanHelperSocket.UTF8String, sizeof(addr.sun_path) - 1);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        if (errOut) *errOut = @"组件未连接";
        return nil;
    }

    NSData *body = [NSJSONSerialization dataWithJSONObject:req options:0 error:nil];
    NSMutableData *out = [body mutableCopy] ?: [NSMutableData data];
    uint8_t nl = '\n';
    [out appendBytes:&nl length:1];
    const uint8_t *bytes = out.bytes;
    size_t left = out.length;
    while (left > 0) {
        ssize_t n = write(fd, bytes, left);
        if (n <= 0) break;
        bytes += n; left -= (size_t)n;
    }

    NSMutableData *in = [NSMutableData data];
    uint8_t buf[512];
    while (1) {
        ssize_t n = read(fd, buf, sizeof(buf));
        if (n <= 0) break;
        [in appendBytes:buf length:(NSUInteger)n];
        if (memchr(buf, '\n', (size_t)n) || in.length > 8192) break;
    }
    close(fd);

    NSDictionary *resp = [NSJSONSerialization JSONObjectWithData:in options:0 error:nil];
    if (![resp isKindOfClass:[NSDictionary class]]) {
        if (errOut) *errOut = @"组件无响应";
        return nil;
    }
    return resp;
}

- (void)refreshExecutorAvailabilityWithCompletion:(void (^)(BOOL))completion {
    BOOL socketExists = [[NSFileManager defaultManager] fileExistsAtPath:kMGFanHelperSocket];
    if (!socketExists) {
        [self setExecutorAvailableInternal:NO error:nil];
        if (completion) completion(NO);
        return;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *err = nil;
        NSDictionary *resp = [self sendHelperJSON:@{@"action": @"ping"} errorOut:&err];
        BOOL ok = [resp[@"ok"] boolValue];
        dispatch_async(dispatch_get_main_queue(), ^{
            MGFanControl *s = weakSelf;
            if (!s) return;
            [s setExecutorAvailableInternal:ok error:ok ? nil : (err ?: @"组件未响应")];
            if (completion) completion(ok);
        });
    });
}

- (void)installHelperWithCompletion:(void (^)(BOOL, NSString *))completion {
    if (_installing) return;
    NSString *src = [[NSBundle mainBundle].bundlePath stringByAppendingPathComponent:@"Contents/Resources/MGFanHelper"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:src]) {
        if (completion) completion(NO, @"App 内找不到 MGFanHelper，请重新安装 MonitorGent");
        return;
    }
    _installing = YES;

    NSString *label = @"com.wilkins.monitorgent.fanhelper";
    NSString *helperDst = [MGFanControl helperInstallPath];
    NSString *plistDst = [MGFanControl helperPlistPath];
    NSString *plist = [NSString stringWithFormat:
        @"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
         "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
         "<plist version=\"1.0\"><dict>\n"
         "<key>Label</key><string>%@</string>\n"
         "<key>ProgramArguments</key><array><string>%@</string><string>--owner-uid</string><string>%u</string></array>\n"
         "<key>RunAtLoad</key><true/>\n"
         "<key>KeepAlive</key><true/>\n"
         "</dict></plist>\n", label, helperDst, (unsigned)getuid()];
    NSString *tmpPlist = [NSTemporaryDirectory() stringByAppendingPathComponent:@"mg-fanhelper.plist"];
    [plist writeToFile:tmpPlist atomically:YES encoding:NSUTF8StringEncoding error:NULL];

    NSString *script = [NSString stringWithFormat:
        @"#!/bin/sh\n"
         "set -e\n"
         "mkdir -p /Library/PrivilegedHelperTools /Library/LaunchDaemons\n"
         "launchctl bootout system/%@ >/dev/null 2>&1 || true\n"
         "cp -f '%@' '%@'\n"
         "chown root:wheel '%@'\n"
         "chmod 755 '%@'\n"
         "cp -f '%@' '%@'\n"
         "chown root:wheel '%@'\n"
         "chmod 644 '%@'\n"
         "launchctl enable system/%@ >/dev/null 2>&1 || true\n"
         "launchctl bootstrap system '%@'\n"
         "sleep 1\n",
        label, src, helperDst, helperDst, helperDst,
        tmpPlist, plistDst, plistDst, plistDst, label, plistDst];
    NSString *tmpScript = [NSTemporaryDirectory() stringByAppendingPathComponent:@"mg-install-fanhelper.sh"];
    [script writeToFile:tmpScript atomically:YES encoding:NSUTF8StringEncoding error:NULL];

    NSString *osa = [NSString stringWithFormat:@"do shell script \"/bin/sh '%@'\" with administrator privileges", tmpScript];

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSTask *task = [[NSTask alloc] init];
        task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/osascript"];
        task.arguments = @[@"-e", osa];
        NSPipe *errPipe = [NSPipe pipe];
        task.standardError = errPipe;
        task.standardOutput = [NSPipe pipe];
        NSError *launchErr = nil;
        BOOL ran = [task launchAndReturnError:&launchErr];
        NSString *errText = @"";
        if (ran) {
            [task waitUntilExit];
            NSData *d = [errPipe.fileHandleForReading readDataToEndOfFile];
            errText = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
        }
        int status = ran ? task.terminationStatus : -1;

        dispatch_async(dispatch_get_main_queue(), ^{
            MGFanControl *s = weakSelf;
            if (!s) return;
            s->_installing = NO;
            if (status != 0) {
                BOOL cancelled = [errText containsString:@"User canceled"] || [errText containsString:@"(-128)"];
                if (completion) completion(NO, cancelled ? @"已取消管理员授权" : @"安装失败，请检查管理员密码后重试");
                return;
            }
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.2 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [s refreshExecutorAvailabilityWithCompletion:^(BOOL ok) {
                    if (completion) completion(ok, ok ? @"调速组件已安装，可以开始控制风扇" : @"组件已安装但未响应，请重启 App 再试");
                }];
            });
        });
    });
}

- (void)sendAllAutoWithCompletion:(nullable void (^)(BOOL ok, NSString *msg))completion {
    _lastSentValid = NO;
    if (!_executorAvailable) {
        if (completion) completion(NO, @"组件未连接");
        return;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *err = nil;
        NSDictionary *resp = [self sendHelperJSON:@{@"action": @"setAuto"} errorOut:&err];
        BOOL ok = [resp[@"ok"] boolValue];
        NSString *msg = resp[@"message"] ?: (err ?: @"");
        if (!ok) NSLog(@"[fan] 交还系统失败：%@", msg);
        if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(ok, msg); });
    });
}

- (void)applySnapshot:(MGSnapshot *)snapshot {
    if (!snapshot) return;

    // 当前热源最高温（单点峰值，用于直通高温保护）
    double hot = NAN;
    double cands[3] = { snapshot.temps.cpuP, snapshot.temps.cpuE, snapshot.temps.gpu };
    const char *hotName = "SoC";
    (void)hotName;
    for (int i = 0; i < 3; i++) {
        if (isnan(cands[i])) continue;
        if (isnan(hot) || cands[i] > hot) hot = cands[i];
    }
    // SoC 组均温（朋友方案：用组均值做热惯性平滑，避免单点毛刺带着曲线抽风）
    double socAvg = hot;
    if (snapshot.tempStats.group[0].count > 0 && !isnan(snapshot.tempStats.group[0].avg)) {
        socAvg = snapshot.tempStats.group[0].avg;
    }

    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (!isnan(socAvg) && isfinite(socAvg)) {
        if (!_hasSmoothedTemp) {
            _smoothedTemp = socAvg;
            _controlTemp = socAvg;
            _hasSmoothedTemp = YES;
            _coolDownSince = 0;
        } else {
            double dt = (_lastTempSampleAt > 0) ? fmax(0.2, fmin(10.0, now - _lastTempSampleAt)) : 1.0;
            double rawDelta = socAvg - _smoothedTemp;
            double clampedDelta = fmax(-6.0, fmin(8.0, rawDelta));
            double targetT = _smoothedTemp + clampedDelta;
            // 非对称一阶低通（EMA）：升温 τ=6s，降温 τ=14s
            double tau = (targetT >= _smoothedTemp) ? 6.0 : 14.0;
            double alpha = 1.0 - exp(-dt / tau);
            _smoothedTemp += alpha * (targetT - _smoothedTemp);

            // 降温滞回：升温紧跟平滑温度；降温需持续低 ≥1.5°C 满 4 秒后才缓慢跟降
            if (_smoothedTemp >= _controlTemp) {
                _controlTemp = _smoothedTemp;
                _coolDownSince = 0;
            } else if ((_controlTemp - _smoothedTemp) >= 1.5) {
                if (_coolDownSince <= 0) {
                    _coolDownSince = now;
                } else if ((now - _coolDownSince) >= 4.0) {
                    double stepAlpha = 1.0 - exp(-dt / 8.0);
                    _controlTemp += stepAlpha * (_smoothedTemp - _controlTemp);
                }
            } else {
                _coolDownSince = 0;
            }
        }
        _lastTempSampleAt = now;
    }

    if (!isnan(hot) && isfinite(hot) && hot >= 98.0) _highPeakStreak++;
    else _highPeakStreak = 0;

    if (snapshot.fans.count <= 0) return;
    if (_mode == MGFanModeAuto || !_executorAvailable) return;

    // 安全护栏 1：单点最高温 ≥ 96 °C 立刻交还系统（组件侧看门狗也会独立兜底）
    if (!isnan(hot) && hot >= 96.0) {
        [self handbackToSystemWithReason:[NSString stringWithFormat:@"高温回退 · %.1f °C", hot]];
        return;
    }
    // 安全护栏 2：平滑控制温 ≥ 95 °C 或峰值连续 ≥ 98 °C，交还系统满速保护
    double effTemp = _hasSmoothedTemp ? _controlTemp : hot;
    if ((!isnan(effTemp) && effTemp >= 95.0) || _highPeakStreak >= 2) {
        NSString *why = (!isnan(effTemp) && effTemp >= 95.0)
            ? [NSString stringWithFormat:@"高温回退 · 控制温 %.1f °C", effTemp]
            : @"高温回退 · 峰值连续 ≥ 98 °C";
        [self handbackToSystemWithReason:why];
        return;
    }

    MGFan fan0 = snapshot.fans.fan[0];
    double targetPercent = 0;
    if (_mode == MGFanModeManual) {
        targetPercent = [MGFanControl clampPercent:self.manualPercent];
    } else if (_mode == MGFanModeCurve) {
        if (isnan(effTemp)) return;
        targetPercent = [self curvePercentForTemperature:effTemp];
    } else {
        return;
    }

    double desired = [MGFanControl rpmForPercent:targetPercent
                                          minRPM:fan0.minRPM maxRPM:fan0.maxRPM];
    if (isnan(desired)) return;

    // 转速缓升缓降（曲线模式）：常规 +140 RPM/s、≥80°C 加快到 +280 RPM/s，减速 -85 RPM/s
    double target = desired;
    if (_mode == MGFanModeCurve) {
        double baseRPM = (_hasWrittenRPM && fan0.hwMode == 1)
            ? _lastWrittenRPM
            : ((!isnan(fan0.actualRPM) && fan0.actualRPM > 0) ? fan0.actualRPM : desired);
        double rampDt = (_lastRampAt > 0) ? fmax(0.5, fmin(2.5, now - _lastRampAt)) : 1.5;
        double maxUp = (!isnan(effTemp) && effTemp >= 80.0 ? 280.0 : 140.0) * rampDt;
        double maxDown = 85.0 * rampDt;
        double diff = desired - baseRPM;
        if (diff > maxUp) target = baseRPM + maxUp;
        else if (diff < -maxDown) target = baseRPM - maxDown;
        target = fmax(fan0.minRPM, fmin(fan0.maxRPM, round(target)));
    }

    BOOL modeChanged = (!_lastSentValid || _lastSentMode != _mode);
    _lastSentValid = YES;
    _lastSentMode = _mode;

    // 助手 35 秒心跳超时会自动交还，所以每 1 秒采样顺便发一次（同时也刷新目标转速）
    if (!modeChanged && fabs(target - _targetRPM) < 8.0 && (now - _lastHeartbeatAt) < 10.0) return;
    _targetRPM = target;
    _lastHeartbeatAt = now;
    _lastRampAt = now;
    _hasWrittenRPM = YES;
    _lastWrittenRPM = target;

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *err = nil;
        NSDictionary *resp = [weakSelf sendHelperJSON:@{@"action": @"setTargetRPM",
                                                        @"targetRPM": @(target)} errorOut:&err];
        BOOL ok = [resp[@"ok"] boolValue];
        if (!ok) {
            dispatch_async(dispatch_get_main_queue(), ^{
                MGFanControl *s = weakSelf;
                if (!s) return;
                s.lastExecutorError = resp[@"message"] ?: (err ?: @"写入失败");
                if (s.onStateChanged) s.onStateChanged();
            });
        }
    });
}

- (BOOL)experimentalEnabled {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kMGFanExperimentKey];
}

/// 记一条事件：风扇页页脚、以后的告警卡片都读这一个字符串
- (void)noteEvent:(NSString *)text {
    self.lastEventText = text;
    NSLog(@"[fan] %@", text);
}

- (void)handbackToSystemWithReason:(NSString *)reason {
    BOOL wasManual = (_mode != MGFanModeAuto);
    _mode = MGFanModeAuto;
    _hasWrittenRPM = NO;
    _lastRampAt = 0;
    _coolDownSince = 0;
    [[NSUserDefaults standardUserDefaults] setInteger:MGFanModeAuto forKey:kMGFanModeKey];
    if (_executorAvailable) [self sendAllAutoWithCompletion:nil];
    if (wasManual) {
        [self noteEvent:[NSString stringWithFormat:@"交还系统 · %@", reason]];
    } else {
        [self noteEvent:[NSString stringWithFormat:@"本就在系统自动 · %@", reason]];
    }
}

- (BOOL)startDustBurst:(NSTimeInterval)seconds {
    if (_dustActive) return NO;
    if (seconds < 3)  seconds = 3;
    if (seconds > 30) seconds = 30;

    self.dustActive = YES;
    self.dustPreviousMode = _mode;
    [self noteEvent:[NSString stringWithFormat:@"除尘开始 · 满速 %.0f 秒", seconds]];
    if (!self.executorAvailable) {
        NSLog(@"[fan] dry-run 除尘：目标 F0Tg = F0Mx，%.0f 秒后恢复（本机未写 SMC）", seconds);
    }

    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        MGFanControl *s = weakSelf;
        if (!s) return;
        s.dustActive = NO;
        NSString *back = (s.dustPreviousMode == MGFanModeAuto) ? @"系统自动"
                       : (s.dustPreviousMode == MGFanModeManual ? @"定速" : @"温控曲线");
        [s noteEvent:[NSString stringWithFormat:@"除尘结束 · 恢复%@", back]];
    });
    return YES;
}

- (void)noteModeEvent:(MGFanMode)mode {
    if (mode == MGFanModeManual) {
        [self noteEvent:[NSString stringWithFormat:@"已接管 · 手动定速 %.0f%%", self.manualPercent]];
    } else if (mode == MGFanModeCurve) {
        [self noteEvent:@"已接管 · 温控曲线"];
    }
}

- (void)setMode:(MGFanMode)mode {
    _mode = mode;
    _lastSentValid = NO;
    [[NSUserDefaults standardUserDefaults] setInteger:mode forKey:kMGFanModeKey];
}

- (void)setManualPercent:(double)manualPercent {
    _manualPercent = [MGFanControl clampPercent:manualPercent];
    [[NSUserDefaults standardUserDefaults] setDouble:_manualPercent forKey:kMGFanManualPctKey];
}

#pragma mark - 纯计算

+ (NSArray<NSValue *> *)defaultCurve {
    // 保守起点：50°C 才开始转，95°C 全速。宁可吵一点，也不要在用户不知情时压低散热。
    MGFanCurvePoint pts[] = {
        {50.0,   0.0},
        {60.0,  25.0},
        {75.0,  55.0},
        {88.0,  85.0},
        {95.0, 100.0},
    };
    NSMutableArray *arr = [NSMutableArray array];
    for (size_t i = 0; i < sizeof(pts) / sizeof(pts[0]); i++) {
        [arr addObject:[NSValue valueWithBytes:&pts[i] objCType:@encode(MGFanCurvePoint)]];
    }
    return arr;
}

+ (double)clampPercent:(double)percent {
    if (isnan(percent)) return 0;
    return MAX(0.0, MIN(100.0, percent));
}

+ (double)percentForTemperature:(double)tempC curve:(NSArray<NSValue *> *)curve {
    if (isnan(tempC) || curve.count == 0) return 0;

    NSMutableArray<NSValue *> *sorted = [curve mutableCopy];
    [sorted sortUsingComparator:^NSComparisonResult(NSValue *a, NSValue *b) {
        MGFanCurvePoint pa, pb;
        [a getValue:&pa size:sizeof(pa)];
        [b getValue:&pb size:sizeof(pb)];
        if (pa.temp < pb.temp) return NSOrderedAscending;
        if (pa.temp > pb.temp) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    MGFanCurvePoint first, last;
    [sorted.firstObject getValue:&first size:sizeof(first)];
    [sorted.lastObject getValue:&last size:sizeof(last)];
    if (tempC <= first.temp) return [MGFanControl clampPercent:first.percent];
    if (tempC >= last.temp)  return [MGFanControl clampPercent:last.percent];

    for (NSUInteger i = 0; i + 1 < sorted.count; i++) {
        MGFanCurvePoint a, b;
        [sorted[i] getValue:&a size:sizeof(a)];
        [sorted[i + 1] getValue:&b size:sizeof(b)];
        if (tempC >= a.temp && tempC <= b.temp) {
            double span = b.temp - a.temp;
            if (span <= 0) return [MGFanControl clampPercent:b.percent];
            double k = (tempC - a.temp) / span;
            return [MGFanControl clampPercent:a.percent + (b.percent - a.percent) * k];
        }
    }
    return [MGFanControl clampPercent:last.percent];
}

+ (double)rpmForPercent:(double)percent minRPM:(double)minRPM maxRPM:(double)maxRPM {
    double p = [MGFanControl clampPercent:percent];
    if (isnan(minRPM) || isnan(maxRPM) || maxRPM <= minRPM) return NAN;
    double rpm = minRPM + (maxRPM - minRPM) * (p / 100.0);
    return MAX(minRPM, MIN(maxRPM, rpm));
}

- (double)targetRPMForFan:(int)index snapshot:(MGSnapshot *)snapshot curveTemp:(double)tempC {
    if (!snapshot || index < 0 || index >= snapshot.fans.count) return NAN;
    MGFan fan = snapshot.fans.fan[index];

    double percent = 0;
    switch (self.mode) {
        case MGFanModeManual:
            percent = [MGFanControl clampPercent:self.manualPercent];
            break;
        case MGFanModeCurve:
            percent = [self curvePercentForTemperature:tempC];
            break;
        case MGFanModeAuto:
        default:
            // 系统自动：不做任何计算，交还给 SMC 自己
            return NAN;
    }
    return [MGFanControl rpmForPercent:percent minRPM:fan.minRPM maxRPM:fan.maxRPM];
}

- (NSString *)dryRunLineForFan:(int)index snapshot:(MGSnapshot *)snapshot curveTemp:(double)tempC {
    double target = [self targetRPMForFan:index snapshot:snapshot curveTemp:tempC];
    if (isnan(target)) {
        return [NSString stringWithFormat:@"[dry-run] F%dMd → 0（系统自动，不写）", index];
    }
    return [NSString stringWithFormat:@"[dry-run] 将会写 F%dTg = %.0f rpm（模式 %ld，输入温度 %.1f°C）",
            index, target, (long)self.mode, tempC];
}

#pragma mark - 诊断报告

+ (NSString *)diagnosticReportForSnapshot:(MGSnapshot *)snapshot
                                   model:(NSString *)model
                                    chip:(NSString *)chip {
    NSMutableString *out = [NSMutableString string];
    NSDateFormatter *fmt = [[NSDateFormatter alloc] init];
    fmt.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSString *ver = [[NSBundle mainBundle] infoDictionary][@"CFBundleShortVersionString"] ?: @"dev";

    [out appendString:@"MonitorGent 风扇诊断报告\n"];
    [out appendFormat:@"生成时间   %@\n", [fmt stringFromDate:[NSDate date]]];
    [out appendFormat:@"App 版本   %@\n", ver];
    [out appendFormat:@"机型       %@\n", model.length ? model : @"—"];
    [out appendFormat:@"芯片       %@\n", chip.length ? chip : @"—"];
    [out appendFormat:@"系统       %@\n", NSProcessInfo.processInfo.operatingSystemVersionString];
    [out appendString:@"\n"];

    const MGFans f = snapshot.fans;
    [out appendFormat:@"FNum = %d\n", f.count];

    if (f.count <= 0) {
        [out appendString:@"\n结论：这台机器没有风扇（FNum 读为 0），不需要调速功能。\n"];
    } else {
        [out appendString:@"\n逐台风扇（SMC 原始读数）：\n"];
        for (int i = 0; i < f.count; i++) {
            MGFan fan = f.fan[i];
            [out appendFormat:@"  风扇 %d\n", i + 1];
            [out appendFormat:@"    F%dAc（当前） %@\n", i, [self rpmText:fan.actualRPM]];
            [out appendFormat:@"    F%dMn（下限） %@\n", i, [self rpmText:fan.minRPM]];
            [out appendFormat:@"    F%dMx（上限） %@\n", i, [self rpmText:fan.maxRPM]];
            [out appendFormat:@"    F%dTg（目标） %@\n", i, [self rpmText:fan.targetRPM]];
            [out appendFormat:@"    F%dMd（模式） %@\n", i,
                (fan.hwMode < 0) ? @"读不到" : [NSString stringWithFormat:@"%d（%@）", fan.hwMode,
                    fan.hwMode == 1 ? @"已被接管" : @"系统自动"]];
        }

        [out appendString:@"\n温度（供曲线参考）：\n"];
        [out appendFormat:@"  CPU-P     %@\n", [self tempText:snapshot.temps.cpuP]];
        [out appendFormat:@"  CPU-E     %@\n", [self tempText:snapshot.temps.cpuE]];
        [out appendFormat:@"  GPU       %@\n", [self tempText:snapshot.temps.gpu]];
        [out appendFormat:@"  整机功耗  %@\n", isnan(snapshot.power.systemLoadW)
            ? @"—" : [NSString stringWithFormat:@"%.2f W", snapshot.power.systemLoadW]];

        [out appendString:@"\n判读提示：\n"];
        [out appendString:@"  · F*Mn / F*Mx 是该风扇允许写入的物理范围，写超出会被 SMC 拒绝\n"];
        [out appendString:@"  · F*Md = 0 表示系统在管；= 1 表示已有工具接管，装我们的组件前应先让它退出\n"];
        [out appendString:@"  · F*Ac 与 F*Tg 通常很接近（差几十转），若相差很大说明正在变速过程中\n"];
    }

    [out appendString:@"\n—— 这份报告只读 SMC，不写任何键。\n"];
    return out;
}

+ (NSString *)rpmText:(double)v {
    return isnan(v) ? @"读不到" : [NSString stringWithFormat:@"%.0f RPM", v];
}

+ (NSString *)tempText:(double)v {
    return isnan(v) ? @"读不到" : [NSString stringWithFormat:@"%.1f °C", v];
}

#pragma mark - 自检

+ (BOOL)runSelfTest {
    BOOL ok = YES;
    printf("[风扇调速逻辑]\n");

    // 钳制
    if ([self clampPercent:-5] != 0 || [self clampPercent:105] != 100) {
        printf("  ✗ 百分比钳制\n"); ok = NO;
    }
    // 百分比 → RPM，且必须落在物理范围内
    if (fabs([self rpmForPercent:50 minRPM:1200 maxRPM:6800] - 4000) > 0.5) {
        printf("  ✗ 50%% 应等于 4000 RPM\n"); ok = NO;
    }
    if ([self rpmForPercent:0 minRPM:1200 maxRPM:6800] != 1200 ||
        [self rpmForPercent:100 minRPM:1200 maxRPM:6800] != 6800) {
        printf("  ✗ 端点 RPM\n"); ok = NO;
    }
    if (!isnan([self rpmForPercent:50 minRPM:NAN maxRPM:6800])) {
        printf("  ✗ 量程不可用时应返回 NAN\n"); ok = NO;
    }

    // 曲线插值：端点、中点、越界
    NSArray *curve = [self defaultCurve];
    if (fabs([self percentForTemperature:50 curve:curve] - 0) > 0.01 ||
        fabs([self percentForTemperature:95 curve:curve] - 100) > 0.01) {
        printf("  ✗ 曲线端点\n"); ok = NO;
    }
    if (fabs([self percentForTemperature:40 curve:curve] - 0) > 0.01 ||
        fabs([self percentForTemperature:120 curve:curve] - 100) > 0.01) {
        printf("  ✗ 曲线越界应取端点\n"); ok = NO;
    }
    // 60°C 落在 (50,0)–(60,25) 之间，应正好 25
    if (fabs([self percentForTemperature:60 curve:curve] - 25) > 0.01) {
        printf("  ✗ 60°C 应为 25%%（实际 %.2f）\n", [self percentForTemperature:60 curve:curve]);
        ok = NO;
    }
    // 单调性：温度升，百分比不能降
    double prev = -1;
    for (double t = 30; t <= 110; t += 1.0) {
        double p = [self percentForTemperature:t curve:curve];
        if (p < prev - 0.001) { printf("  ✗ 曲线在 %.0f°C 处不单调\n", t); ok = NO; break; }
        prev = p;
    }
    // 曲线必须钳在 0–100
    for (double t = -10; t <= 150; t += 5.0) {
        double p = [self percentForTemperature:t curve:curve];
        if (p < 0 || p > 100) { printf("  ✗ 曲线输出越界 %.1f\n", p); ok = NO; break; }
    }

    // 预设 / 可编辑曲线（朋友版 UI 的底层）：切换预设、匹配预设、拖动夹取、恢复原曲线
    {
        MGFanControl *fc = [self shared];
        NSArray *orig = [[[NSUserDefaults standardUserDefaults] arrayForKey:kMGFanCurveKey] copy];
        [fc applyPreset:MGFanPresetTurbo];
        if ([fc matchedPresetIndex] != MGFanPresetTurbo) { printf("  ✗ 预设匹配失败（激进）\n"); ok = NO; }
        if (fabs([fc curvePercentForTemperature:38] - 30) > 0.01) { printf("  ✗ 激进预设 38°C 应 30%%\n"); ok = NO; }
        if (fabs([fc curvePercentForTemperature:84] - 100) > 0.01) { printf("  ✗ 激进预设 84°C 应 100%%\n"); ok = NO; }
        [fc applyPreset:MGFanPresetSilent];
        if ([fc matchedPresetIndex] != MGFanPresetSilent) { printf("  ✗ 预设匹配失败（静音）\n"); ok = NO; }
        // 拖动节点：温度必须被相邻点夹住，百分比取整 5%
        [fc setCurvePoint:(MGFanCurvePoint){150, 103} atIndex:0 commit:NO];   // 0 号点上限 = 62-2 = 60
        MGFanCurvePoint p0 = [fc curvePointAtIndex:0];
        if (fabs(p0.temp - 60) > 0.01 || fabs(p0.percent - 100) > 0.01) {
            printf("  ✗ 曲线节点夹取失败（%.1f°C/%.1f%%）\n", p0.temp, p0.percent); ok = NO;
        }
        if ([fc matchedPresetIndex] != -1) { printf("  ✗ 手动改曲线后不应再匹配预设\n"); ok = NO; }
        // 节点顺序必须保持严格递增
        BOOL ordered = YES;
        for (NSInteger i = 1; i < kMGFanCurvePoints; i++) {
            if ([fc curvePointAtIndex:i].temp <= [fc curvePointAtIndex:i - 1].temp) ordered = NO;
        }
        if (!ordered) { printf("  ✗ 曲线节点顺序被破坏\n"); ok = NO; }
        // 还原原曲线，别污染用户配置
        if (orig) {
            [[NSUserDefaults standardUserDefaults] setObject:orig forKey:kMGFanCurveKey];
        } else {
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:kMGFanCurveKey];
        }
        [fc loadCurveFromDefaults];
        [fc applyPreset:MGFanPresetBalanced];
        if (orig) [[NSUserDefaults standardUserDefaults] setObject:orig forKey:kMGFanCurveKey];
        else [[NSUserDefaults standardUserDefaults] removeObjectForKey:kMGFanCurveKey];
        [fc loadCurveFromDefaults];
    }

    // 状态机：交还 / 除尘（会改 NSUserDefaults，测完还原，别弄坏用户设置）
    {
        MGFanControl *fc = [self shared];
        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        MGFanMode saved = fc.mode;
        double savedPct = fc.manualPercent;

        fc.mode = MGFanModeManual;
        fc.manualPercent = 40;
        [fc handbackToSystemWithReason:@"自检"];
        if (fc.mode != MGFanModeAuto) { printf("  ✗ 交还后应回到系统自动\n"); ok = NO; }
        if (![fc.lastEventText containsString:@"交还系统"]) {
            printf("  ✗ 交还未记事件\n"); ok = NO;
        }

        BOOL first = [fc startDustBurst:3];
        BOOL second = [fc startDustBurst:3];
        if (!first || second) { printf("  ✗ 除尘应只允许排程一次\n"); ok = NO; }
        if (!fc.dustActive) { printf("  ✗ 除尘排程后应处于激活态\n"); ok = NO; }
        if (![[fc.lastEventText description] containsString:@"除尘"]) {
            printf("  ✗ 除尘未记事件\n"); ok = NO;
        }
        // 越界秒数应被钳到 3–30
        if ([fc startDustBurst:0]) { printf("  ✗ 除尘期间的重复请求应被拒绝\n"); ok = NO; }

        fc.mode = saved;
        fc.manualPercent = savedPct;
        (void)d;
    }

    // 执行层必须还没接上——接上却忘了改 UI 会很糟糕，这里做个提醒
    if ([self shared].executorAvailable) {
        printf("  ! 执行层可用：请确认界面已不再是「只读」\n");
    }

    if (ok) printf("  ✓ 钳制 / 曲线插值 / 单调性 / 端点 全部通过\n");
    return ok;
}

@end

#pragma mark - 诊断采集

@implementation MGFanProbe {
    NSFileHandle *_handle;
    NSDateFormatter *_fmt;
    NSTimer *_stopTimer;
}

+ (instancetype)shared {
    static MGFanProbe *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[MGFanProbe alloc] init]; });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _fmt = [[NSDateFormatter alloc] init];
        _fmt.dateFormat = @"HH:mm:ss.SSS";
        _directory = [NSHomeDirectory() stringByAppendingPathComponent:
                      @"Library/Application Support/MonitorGent/fan-probe"];
    }
    return self;
}

- (void)startRecording:(NSTimeInterval)seconds {
    if (_handle) [self stopRecording];

    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:_directory withIntermediateDirectories:YES attributes:nil error:NULL];

    NSDateFormatter *stamp = [[NSDateFormatter alloc] init];
    stamp.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *name = [NSString stringWithFormat:@"fan-probe-%@.csv", [stamp stringFromDate:[NSDate date]]];
    NSString *path = [_directory stringByAppendingPathComponent:name];

    [fm createFileAtPath:path contents:nil attributes:nil];
    _handle = [NSFileHandle fileHandleForWritingAtPath:path];
    _currentPath = path;

    NSString *header = @"time,FNum,F0Ac,F0Mn,F0Mx,F0Tg,F0Md,F1Ac,F1Mn,F1Mx,F1Tg,F1Md,"
                        "cpuP,cpuE,gpu,sysW,socW,cpuPct,gpuPct\n";
    [_handle writeData:[header dataUsingEncoding:NSUTF8StringEncoding]];
    _recording = YES;

    printf("[fan-probe] 开始记录 → %s\n", path.UTF8String);
    if (seconds > 0) {
        _stopTimer = [NSTimer scheduledTimerWithTimeInterval:seconds repeats:NO block:^(NSTimer *t) {
            [self stopRecording];
        }];
    }
}

- (void)stopRecording {
    if (_stopTimer) { [_stopTimer invalidate]; _stopTimer = nil; }
    if (!_handle) return;
    [_handle closeFile];
    _handle = nil;
    _recording = NO;
    printf("[fan-probe] 记录结束 → %s\n", _currentPath.UTF8String ?: "-");
}

- (void)appendSnapshot:(MGSnapshot *)s {
    if (!_handle || !s) return;
    const MGFans f = s.fans;
    double ac[2] = {NAN, NAN}, mn[2] = {NAN, NAN}, mx[2] = {NAN, NAN}, tg[2] = {NAN, NAN};
    int md[2] = {-1, -1};
    for (int i = 0; i < f.count && i < 2; i++) {
        ac[i] = f.fan[i].actualRPM; mn[i] = f.fan[i].minRPM;
        mx[i] = f.fan[i].maxRPM;    tg[i] = f.fan[i].targetRPM;
        md[i] = f.fan[i].hwMode;
    }
    NSString *num = @"%.1f";
    NSMutableString *row = [NSMutableString string];
    [row appendFormat:@"%@,%d", [_fmt stringFromDate:[NSDate date]], f.count];
    double vals[8] = {ac[0], mn[0], mx[0], tg[0], ac[1], mn[1], mx[1], tg[1]};
    for (int i = 0; i < 4; i++) [row appendFormat:@",%@", isnan(vals[i]) ? @"" : [NSString stringWithFormat:num, vals[i]]];
    [row appendFormat:@",%d", md[0]];
    for (int i = 4; i < 8; i++) [row appendFormat:@",%@", isnan(vals[i]) ? @"" : [NSString stringWithFormat:num, vals[i]]];
    [row appendFormat:@",%d", md[1]];
    [row appendFormat:@",%@", isnan(s.temps.cpuP) ? @"" : [NSString stringWithFormat:@"%.1f", s.temps.cpuP]];
    [row appendFormat:@",%@", isnan(s.temps.cpuE) ? @"" : [NSString stringWithFormat:@"%.1f", s.temps.cpuE]];
    [row appendFormat:@",%@", isnan(s.temps.gpu) ? @"" : [NSString stringWithFormat:@"%.1f", s.temps.gpu]];
    [row appendFormat:@",%@", isnan(s.power.systemLoadW) ? @"" : [NSString stringWithFormat:@"%.2f", s.power.systemLoadW]];
    [row appendFormat:@",%@", isnan(s.power.socW) ? @"" : [NSString stringWithFormat:@"%.2f", s.power.socW]];
    [row appendFormat:@",%.0f,%.0f\n", s.cpu.total * 100.0, (s.gpuUtil < 0 ? 0 : s.gpuUtil * 100.0)];
    [_handle writeData:[row dataUsingEncoding:NSUTF8StringEncoding]];
}

- (NSArray<NSString *> *)recordedFiles {
    NSArray *items = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:_directory error:NULL];
    NSMutableArray *csv = [NSMutableArray array];
    for (NSString *n in items) {
        if ([n.pathExtension.lowercaseString isEqualToString:@"csv"]) [csv addObject:n];
    }
    return [csv sortedArrayUsingSelector:@selector(compare:)];
}

@end
