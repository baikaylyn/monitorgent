//
//  MGSampler.h
//  MonitorGent
//

#import <Foundation/Foundation.h>
#import "MGTypes.h"

NS_ASSUME_NONNULL_BEGIN

@protocol MGSamplerDelegate <NSObject>
- (void)samplerDidUpdate:(MGSnapshot *)snapshot;
@end

@interface MGSampler : NSObject

@property (nonatomic, weak) id<MGSamplerDelegate> delegate;

/// 采样间隔，秒。默认 1.0。改这个值会重启定时器。
@property (nonatomic) NSTimeInterval interval;

/// 是否采集 SoC 功率分解（IOReport）。关闭可省一点 CPU。
@property (nonatomic) BOOL energyEnabled;

- (void)start;
- (void)stop;
/// 彻底停止：结束 timer 以及网络探针 / 频率 / 能耗子采样器（看门狗重建、退出时用）
- (void)invalidate;

/// 同步采一次（面板刚打开时用来立即刷新，不等下一个 tick）
- (MGSnapshot *)sampleOnce;
/// 带超时的同步采样：采样队列被阻塞时返回 nil，避免卡住主线程
- (nullable MGSnapshot *)sampleOnceWithTimeout:(NSTimeInterval)timeout;

/// 启动时的静态环境信息
@property (nonatomic, readonly, copy) NSString *chipName;
@property (nonatomic, readonly) BOOL smcAvailable;
@property (nonatomic, readonly) BOOL energyAvailable;
@property (nonatomic, readonly) BOOL freqAvailable;

@end

/// 命令行电池诊断输出（`--battery-probe`），打印系统口径与各容量字段。
void MGPrintBatteryProbe(void);

NS_ASSUME_NONNULL_END
