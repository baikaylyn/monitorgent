//
//  MGThrottle.m
//  MonitorGent
//

#import "MGThrottle.h"
#include <math.h>

@implementation MGThrottleState
- (instancetype)init {
    self = [super init];
    if (self) {
        _freqRatio = NAN;
        _currentTemp = NAN;
        _reason = @"";
    }
    return self;
}
@end

@implementation MGThrottle {
    NSString *_path;
    MGThrottleState *_state;
    NSString *_day;

    NSUInteger _hotCount;
    NSUInteger _coolCount;
    NSTimeInterval _runStart;
    NSTimeInterval _lastPersist;
    CFTimeInterval _lastTick;
    NSMutableDictionary<NSString *, NSNumber *> *_dailySeconds;   // day → 降频秒数（保留 30 天）
}

- (instancetype)init { return [self initWithStatePath:nil]; }

- (instancetype)initWithStatePath:(NSString *)path {
    self = [super init];
    if (self) {
        if (!path.length) {
            NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:
                             @"Library/Application Support/MonitorGent"];
            [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                     withIntermediateDirectories:YES attributes:nil error:NULL];
            path = [dir stringByAppendingPathComponent:@"throttle.json"];
        }
        _path = [path copy];
        _dailySeconds = [NSMutableDictionary dictionary];
        _state = [[MGThrottleState alloc] init];
        _day = [self todayString];
        [self load];
    }
    return self;
}

- (NSString *)todayString {
    static NSDateFormatter *df;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        df = [[NSDateFormatter alloc] init];
        df.dateFormat = @"yyyy-MM-dd";
    });
    return [df stringFromDate:[NSDate date]];
}

#pragma mark - 持久化

- (void)load {
    NSData *data = [NSData dataWithContentsOfFile:_path];
    if (!data) return;
    NSDictionary *d = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![d isKindOfClass:NSDictionary.class]) return;

    // 每日降频秒数与当天累计无关，跨天也要带过来（这是「哪天在压」唯一的来源）
    NSDictionary *daily = d[@"daily"];
    if ([daily isKindOfClass:NSDictionary.class]) {
        for (NSString *k in daily) {
            NSNumber *v = daily[k];
            if ([k isKindOfClass:NSString.class] && [v isKindOfClass:NSNumber.class]) {
                _dailySeconds[k] = v;
            }
        }
    }

    if (![[d[@"day"] description] isEqualToString:_day]) return;   // 当天累计：跨天不带
    _state.secondsToday = [d[@"seconds"] doubleValue];
    _state.peakTempToday = [d[@"peak"] doubleValue];
}

- (void)persist {
    NSString *day = _day ?: [self todayString];
    _dailySeconds[day] = @(_state.secondsToday);

    // 只留最近 30 天，避免文件无限长
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd";
    NSString *cutoff = [df stringFromDate:[NSDate dateWithTimeIntervalSinceNow:-30 * 86400.0]];
    for (NSString *k in [_dailySeconds allKeys]) {
        if ([k compare:cutoff] == NSOrderedAscending) [_dailySeconds removeObjectForKey:k];
    }

    NSDictionary *d = @{
        @"day": day,
        @"seconds": @(_state.secondsToday),
        @"peak": @(isnan(_state.peakTempToday) ? 0 : _state.peakTempToday),
        @"daily": [_dailySeconds copy],
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:d options:0 error:NULL];
    [data writeToFile:_path atomically:YES];
}

- (void)rolloverIfNeeded {
    NSString *today = [self todayString];
    if ([today isEqualToString:_day]) return;
    _day = today;
    _state.secondsToday = 0;
    _state.peakTempToday = NAN;
    _state.throttled = NO;
    _state.currentRun = 0;
    _hotCount = _coolCount = 0;
    [self persist];
}

#pragma mark - 判定

- (void)observeSnapshot:(MGSnapshot *)s {
    if (!s) return;
    [self rolloverIfNeeded];

    // dt：同一进程内用采样时间戳差，重启后第一帧按 1 秒算
    CFTimeInterval now = s.timestamp;
    double dt = 1.0;
    if (_lastTick > 0 && now > _lastTick) dt = MIN(5.0, now - _lastTick);
    _lastTick = now;

    double p = s.tempStats.group[0].count ? s.tempStats.group[0].avg : s.temps.cpuP;
    double e = s.tempStats.group[1].count ? s.tempStats.group[1].avg : s.temps.cpuE;
    double temp = NAN;
    if (!isnan(p)) temp = p;
    if (!isnan(e)) temp = isnan(temp) ? e : MAX(temp, e);

    double ratio = NAN;
    if (s.cpuFreqPMaxMHz > 1 && s.cpuFreqPMHz > 1) ratio = s.cpuFreqPMHz / s.cpuFreqPMaxMHz;

    _state.currentTemp = temp;
    _state.freqRatio = ratio;
    if (!isnan(temp) && (isnan(_state.peakTempToday) || temp > _state.peakTempToday)) {
        _state.peakTempToday = temp;
    }

    BOOL hot = !isnan(temp) && temp >= 88.0;
    BOOL capped = !isnan(ratio) && ratio < 0.88;
    BOOL busy = s.cpu.total > 0.45;
    BOOL candidate = hot && capped && busy;

    if (candidate) { _hotCount++; _coolCount = 0; }
    else           { _hotCount = 0;  _coolCount++; }

    BOOL changed = NO;
    if (!_state.throttled && _hotCount >= 3) {
        _state.throttled = YES;
        _runStart = now;
        _state.currentRun = 0;
        changed = YES;
    } else if (_state.throttled && _coolCount >= 10) {
        _state.throttled = NO;
        _state.currentRun = 0;
        changed = YES;
    }

    if (_state.throttled) {
        _state.secondsToday += dt;
        _state.currentRun += dt;
    }

    // 原因文案只在降频时才有意义
    if (_state.throttled) {
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        if (!isnan(temp)) [parts addObject:[NSString stringWithFormat:@"%.0f°C", temp]];
        if (!isnan(ratio) && s.cpuFreqPMaxMHz > 1) {
            [parts addObject:[NSString stringWithFormat:@"P 核 %.2f / %.2f GHz",
                              s.cpuFreqPMHz / 1000.0, s.cpuFreqPMaxMHz / 1000.0]];
        }
        _state.reason = [parts componentsJoinedByString:@" · "];
    } else {
        _state.reason = @"";
    }

    NSTimeInterval wall = [NSDate timeIntervalSinceReferenceDate];
    if (changed || (_state.throttled && wall - _lastPersist > 10)) {
        _lastPersist = wall;
        [self persist];
    }
}

- (void)flush {
    [self persist];
}

- (NSDictionary<NSString *, NSNumber *> *)dailySecondsMap {
    return [_dailySeconds copy] ?: @{};
}

- (MGThrottleState *)state {
    MGThrottleState *copy = [[MGThrottleState alloc] init];
    copy.throttled = _state.throttled;
    copy.secondsToday = _state.secondsToday;
    copy.peakTempToday = _state.peakTempToday;
    copy.currentTemp = _state.currentTemp;
    copy.freqRatio = _state.freqRatio;
    copy.currentRun = _state.currentRun;
    copy.reason = _state.reason ?: @"";
    return copy;
}

#pragma mark - 自检

/// 造一帧只关心 CPU 温度 / 频率 / 负载的快照
static MGSnapshot *MGThrottleFake(BOOL hot, NSTimeInterval ts) {
    MGSnapshot *s = [[MGSnapshot alloc] init];
    s.timestamp = ts;
    MGCPULoad c;
    memset(&c, 0, sizeof(c));
    c.total = hot ? 0.90 : 0.12;
    c.user = hot ? 0.80 : 0.10;
    c.system = hot ? 0.10 : 0.02;
    s.cpu = c;

    s.cpuFreqPMHz = hot ? 2000 : 4300;
    s.cpuFreqPMaxMHz = 4400;

    MGTemps t;
    memset(&t, 0, sizeof(t));
    t.cpuP = hot ? 96.0 : 52.0;
    t.cpuE = hot ? 88.0 : 48.0;
    s.temps = t;

    MGTempStats st;
    memset(&st, 0, sizeof(st));
    st.group[0] = (MGTempStat){95.0, 96.0, 97.0, 8};
    st.group[1] = (MGTempStat){87.0, 88.0, 89.0, 4};
    s.tempStats = st;
    return s;
}

+ (BOOL)runSelfTest {
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"mg-throttle-%d.json", getpid()]];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];

    MGThrottle *th = [[MGThrottle alloc] initWithStatePath:tmp];
    BOOL ok = YES;

    NSTimeInterval base = [NSDate timeIntervalSinceReferenceDate];
    for (int i = 0; i < 6; i++) [th observeSnapshot:MGThrottleFake(YES, base + i)];
    MGThrottleState *hotState = [th state];
    if (!hotState.throttled) {
        printf("降频自检: ✗ 高温高负载未判定为降频\n");
        ok = NO;
    }
    if (hotState.secondsToday <= 0) {
        printf("降频自检: ✗ 今日降频时长没有累计\n");
        ok = NO;
    }
    // 每日降频秒数（7 天热力卡的数据源）也要在内存里成型
    NSDictionary<NSString *, NSNumber *> *daily = [th dailySecondsMap];
    NSString *today = nil;
    {
        NSDateFormatter *df = [[NSDateFormatter alloc] init];
        df.dateFormat = @"yyyy-MM-dd";
        today = [df stringFromDate:[NSDate date]];
    }
    if ([daily[today] doubleValue] <= 0) {
        printf("降频自检: ✗ 每日降频秒数未记录\n");
        ok = NO;
    }

    for (int i = 0; i < 15; i++) [th observeSnapshot:MGThrottleFake(NO, base + 6 + i)];
    MGThrottleState *coolState = [th state];
    if (coolState.throttled) {
        printf("降频自检: ✗ 温度降下来后没有解除\n");
        ok = NO;
    }

    // 重启后今日累计要能读回来
    MGThrottle *th2 = [[MGThrottle alloc] initWithStatePath:tmp];
    MGThrottleState *reloaded = [th2 state];
    if (fabs(reloaded.secondsToday - coolState.secondsToday) > 0.01) {
        printf("降频自检: ✗ 重启后今日时长丢失（%.1f → %.1f）\n",
               coolState.secondsToday, reloaded.secondsToday);
        ok = NO;
    }

    // 重启后每日降频秒数也要能从 json 的 daily 里读回来
    if ([th2.dailySecondsMap[today] doubleValue] <= 0) {
        printf("降频自检: ✗ 重启后每日降频秒数丢失\n");
        ok = NO;
    }

    printf("降频自检: %s  今日累计 %.0f 秒 · 峰值 %.1f°C\n",
           ok ? "✓ 通过" : "✗ 失败", reloaded.secondsToday, reloaded.peakTempToday);
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    return ok;
}

@end
