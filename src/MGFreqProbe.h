//
//  MGFreqProbe.h
//  MonitorGent
//
//  Apple Silicon 没有 sysctl 暴露当前频率，只能从 IOReport 的 DVFS 驻留状态反推：
//  每个集群（E/P）有一串性能状态 V0…Vn，系统在不同状态间切换并按 24 MHz 计数累计驻留时间；
//  两次采样做差，按各状态对应的频率加权平均，就是这段时间的平均运行频率。
//
//  状态序号与频率表的对应方向已实测确认：空载落在 V0，满载落在 Vn，
//  而电压/频率表是升序，所以 **V0 = 最低频，索引正序对应表项**。
//  实测 M4 P 核满载算出 ~4.4 GHz，与其最高睿频一致。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface MGFreqSample : NSObject
@property (nonatomic) double pMHz;     // P 核集群平均频率，NAN 表示不可用
@property (nonatomic) double eMHz;     // E 核集群平均频率
@property (nonatomic) double pMaxMHz;  // 该集群最高档
@property (nonatomic) double eMaxMHz;
@end

@interface MGFreqProbe : NSObject

@property (nonatomic, readonly) BOOL available;

- (BOOL)start;
- (void)stop;

/// 取一次增量；需要在上一帧之后至少隔 50 ms
- (BOOL)sample:(MGFreqSample *)out;

@end

NS_ASSUME_NONNULL_END
