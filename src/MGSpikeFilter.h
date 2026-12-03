//
//  MGSpikeFilter.h
//  MonitorGent
//
//  逐传感器的读数尖峰过滤：一个 SMC 键偶发读出一个明显不合理的值（比如轻负载下
//  报 102.8°C）时，先按住上一帧的值，等下一帧确认再采纳，否则整条链路
//  （菜单栏、曲线、最高温、告警、降频判据）都会被这一帧带歪。
//  纯逻辑，不碰 IOKit，方便自检直接喂序列。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface MGSpikeFilter : NSObject

/// 每个传感器一个槽位，容量按 SMC 键数量给（本项目最多几十个）
- (instancetype)initWithCapacity:(NSUInteger)capacity;

- (void)reset;

/// 喂一帧读数，返回「应当采用」的值：
/// - 正常：原样返回；
/// - 单帧跳变超过阈值：返回上一帧值（按住），并记为待确认；
/// - 下一帧同向且仍然偏离：判定为真实变化，采纳新值；
/// - NaN：返回 NaN，且不清空状态。
- (double)acceptReading:(double)value atIndex:(NSUInteger)index;

/// 本帧被按住（判为可疑）的传感器数量，调试/自检用
@property (nonatomic, readonly) NSUInteger heldCount;

/// 自检：喂一组合成序列，返回是否全部符合预期
+ (BOOL)runSelfTest;

@end

NS_ASSUME_NONNULL_END
