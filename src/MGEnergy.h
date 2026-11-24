//
//  MGEnergy.h
//  MonitorGent
//
//  IOReport「Energy Model」订阅：每个通道给出的是自上次采样以来累计的能量，
//  除以真实经过的秒数才是功率。iStat 的 CPU/GPU 功率分解就是这么来的。
//
//  IOReport 是私有框架，运行时 dlopen，不参与链接。
//

#import <Foundation/Foundation.h>
#import <QuartzCore/QuartzCore.h>

NS_ASSUME_NONNULL_BEGIN

typedef struct {
    double cpu;
    double gpu;
    double ane;
    double dram;
    double soc;        // cpu + gpu + ane + dram
    double elapsed;    // 本次增量的真实间隔（秒）
    int channelCount;
} MGEnergySample;

@interface MGEnergySampler : NSObject

@property (nonatomic, readonly) BOOL available;

/// 建立订阅并取第一帧作为基准
- (BOOL)start;
- (void)stop;

/// 取一次增量。首次调用前必须 start 并让时间过去一小段。
/// 返回 NO 表示这一帧不可用（例如间隔太短、订阅丢失）。
- (BOOL)sample:(MGEnergySample *)out;

@end

NS_ASSUME_NONNULL_END
