//
//  MGSpikeFilter.m
//  MonitorGent
//

#import "MGSpikeFilter.h"
#import <math.h>

/// 单帧跳变多少度算可疑（真实负载突变在 1 秒内很少超过这个量）
static const double kMGSpikeJump = 18.0;

/// 人类设备上任何传感器都不会越过的区间，越界直接判可疑
static const double kMGSpikeFloor = -30.0;
static const double kMGSpikeCeil = 140.0;

@implementation MGSpikeFilter {
    double *_last;
    double *_pendingValue;
    int *_pendingDir;
    NSUInteger _capacity;
    NSUInteger _held;
}

- (instancetype)initWithCapacity:(NSUInteger)capacity {
    self = [super init];
    if (self) {
        _capacity = MAX(capacity, (NSUInteger)1);
        _last = calloc(_capacity, sizeof(double));
        _pendingValue = calloc(_capacity, sizeof(double));
        _pendingDir = calloc(_capacity, sizeof(int));
        for (NSUInteger i = 0; i < _capacity; i++) {
            _last[i] = NAN;
            _pendingValue[i] = NAN;
        }
    }
    return self;
}

- (void)dealloc {
    free(_last);
    free(_pendingValue);
    free(_pendingDir);
}

- (void)reset {
    for (NSUInteger i = 0; i < _capacity; i++) {
        _last[i] = NAN;
        _pendingValue[i] = NAN;
        _pendingDir[i] = 0;
    }
    _held = 0;
}

- (NSUInteger)heldCount { return _held; }

- (double)acceptReading:(double)value atIndex:(NSUInteger)index {
    if (index >= _capacity) return value;
    if (isnan(value)) return NAN;

    double last = _last[index];

    // 1) 绝对越界：不管上一帧是什么都不采纳
    if (value < kMGSpikeFloor || value > kMGSpikeCeil) {
        // 连续两帧都越界，说明是持续异常（或传感器已坏），仍然按住，但记下状态
        if (_pendingDir[index] == 0) {
            _pendingDir[index] = 1;
            _pendingValue[index] = value;
            _held++;
        }
        return isnan(last) ? NAN : last;
    }

    // 2) 第一帧，没有参考值：直接采纳
    if (isnan(last)) {
        _last[index] = value;
        _pendingDir[index] = 0;
        _pendingValue[index] = NAN;
        return value;
    }

    double d = value - last;

    // 3) 正常范围：采纳并清掉待确认状态
    if (fabs(d) <= kMGSpikeJump) {
        _last[index] = value;
        _pendingDir[index] = 0;
        _pendingValue[index] = NAN;
        return value;
    }

    int dir = d > 0 ? 1 : -1;

    // 4) 上一帧已经报过同向的大跳变：判定为真实变化，采纳
    if (_pendingDir[index] == dir && !isnan(_pendingValue[index])) {
        _last[index] = value;
        _pendingDir[index] = 0;
        _pendingValue[index] = NAN;
        return value;
    }

    // 5) 第一次看到这个大跳变：按住，等下一帧确认
    _pendingDir[index] = dir;
    _pendingValue[index] = value;
    _held++;
    return last;
}

#pragma mark 自检

+ (BOOL)runSelfTest {
    BOOL ok = YES;

    // 单帧尖峰：按住，下一帧回落 → 全程不污染
    MGSpikeFilter *f = [[MGSpikeFilter alloc] initWithCapacity:1];
    double out[6] = {
        [f acceptReading:60.0 atIndex:0],
        [f acceptReading:61.0 atIndex:0],
        [f acceptReading:102.8 atIndex:0],   // 尖峰，按住
        [f acceptReading:60.5 atIndex:0],    // 回落
        [f acceptReading:61.5 atIndex:0],
        [f acceptReading:62.0 atIndex:0],
    };
    if (out[2] != 61.0) { printf("尖峰没被按住：%.1f\n", out[2]); ok = NO; }
    if (out[3] != 60.5 || out[5] != 62.0) { printf("回落/恢复被误伤\n"); ok = NO; }

    // 真实升温：连续两帧同向大跳变 → 第二帧起采纳
    MGSpikeFilter *g = [[MGSpikeFilter alloc] initWithCapacity:1];
    double a = [g acceptReading:50.0 atIndex:0];
    double b = [g acceptReading:80.0 atIndex:0];   // 第一帧按住
    double c = [g acceptReading:96.0 atIndex:0];   // 第二帧确认
    if (a != 50.0 || b != 50.0 || c != 96.0) {
        printf("真实突升判定错：%.1f %.1f %.1f\n", a, b, c);
        ok = NO;
    }

    // 越界值一律不采纳
    MGSpikeFilter *h = [[MGSpikeFilter alloc] initWithCapacity:2];
    (void)[h acceptReading:70.0 atIndex:1];
    double weird = [h acceptReading:512.0 atIndex:1];
    if (weird != 70.0) { printf("越界值没被拦住：%.1f\n", weird); ok = NO; }

    // NaN 既不采纳也不破坏状态
    MGSpikeFilter *k = [[MGSpikeFilter alloc] initWithCapacity:1];
    (void)[k acceptReading:66.0 atIndex:0];
    double nan = [k acceptReading:NAN atIndex:0];
    double after = [k acceptReading:67.0 atIndex:0];
    if (!isnan(nan) || after != 67.0) { printf("NaN 处理错\n"); ok = NO; }

    if (ok) printf("尖峰过滤自检: ✓\n");
    return ok;
}

@end
