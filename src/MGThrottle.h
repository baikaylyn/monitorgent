//
//  MGThrottle.h
//  MonitorGent
//
//  降频判断：把已有的「P 核实时频率 / 峰值频率 / 温度 / 负载」四个数合成一个结论。
//  iStat / Stats 都只给原始数字，不下判断；这条是 MonitorGent 的差异化能力。
//
//  判据：负载 > 45% 且 P 核频率 < 峰值 88% 且 CPU 温度 ≥ 88°C，连续 3 个采样成立才判定。
//  退出更保守（连续 10 个采样不成立才解除），避免在阈值边缘来回跳。
//

#import <Foundation/Foundation.h>
#import "MGTypes.h"

NS_ASSUME_NONNULL_BEGIN

@interface MGThrottleState : NSObject
@property (nonatomic) BOOL throttled;            // 当前是否正在降频
@property (nonatomic) double secondsToday;       // 今日累计降频秒数
@property (nonatomic) double peakTempToday;      // 今日 CPU 最高温
@property (nonatomic) double currentTemp;        // 当前 CPU 温度
@property (nonatomic) double freqRatio;          // P 核实时 / 峰值，NAN = 取不到
@property (nonatomic) NSTimeInterval currentRun; // 本次连续降频秒数
@property (nonatomic, copy) NSString *reason;    // 触发原因（面板展示）
@end

@interface MGThrottle : NSObject

- (instancetype)initWithStatePath:(nullable NSString *)path NS_DESIGNATED_INITIALIZER;
- (instancetype)init;

/// 每个采样帧调用一次（主线程）
- (void)observeSnapshot:(MGSnapshot *)s;

/// 当前状态快照（值类型拷贝，面板随便存）
- (MGThrottleState *)state;

/// 立即把今日累计写盘（退出前调，避免丢掉最后一段）
- (void)flush;

/// 近 30 天每日降频秒数（key = "yyyy-MM-dd"）。用于「近 7 天」热力卡标出哪天在压。
/// 返回的是拷贝，随便存。
- (NSDictionary<NSString *, NSNumber *> *)dailySecondsMap;

/// 命令行自检：热 → 冷 的判定与解除
+ (BOOL)runSelfTest;

@end

NS_ASSUME_NONNULL_END
