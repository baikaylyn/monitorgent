//
//  MGRegistry.h
//  MonitorGent
//
//  指标注册表：历史落盘 / 告警 / 图表共用同一套「指标定义」。
//  以前加一个指标要同时改 Sampler、Types、Panel、Draw 四层；从 1.0 起，
//  凡是要进历史或参与告警的指标，只在这里登记一次。
//

#import <Foundation/Foundation.h>
#import "MGTypes.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MGMetric) {
    MGMetricPower = 0,        // W      整机输入功率
    MGMetricCPUTemp,          // °C     CPU 最高温（P/E 取大）
    MGMetricCPULoad,          // %      CPU 总占用
    MGMetricMemoryUsed,       // %      内存已用占比
    MGMetricMemoryPressure,   // %      不可回收占比（与面板压力口径一致）
    MGMetricNetDown,          // B/s    下行
    MGMetricNetUp,            // B/s    上行
    MGMetricDiskRead,         // B/s    磁盘读
    MGMetricDiskWrite,        // B/s    磁盘写
    MGMetricBattery,          // %      系统电量
    MGMetricBatteryTemp,      // °C     电池温度
    MGMetricBatteryHealth,    // %      电池健康度
    MGMetricGPU,              // %      GPU 利用率
    MGMetricFanRPM,           // RPM    风扇转速（无风扇机型恒为 NAN）
    MGMetricCount
};

/// SQLite 里存的名字（短、稳定，改名字等于改历史）
NSString *MGMetricKey(MGMetric m);

/// 中文名（面板与通知文案用）
NSString *MGMetricTitle(MGMetric m);

/// 单位，仅用于文案，"%" 已包含在 format 里
NSString *MGMetricUnit(MGMetric m);

/// 从一帧快照取值；取不到返回 NAN（写历史与判告警都靠这个约定跳过）
double MGMetricValue(MGMetric m, MGSnapshot *_Nullable s);

/// 人类可读格式：45.2 W / 62.4 °C / 58% / 2.4 MB/s
NSString *MGMetricFormat(MGMetric m, double v);

/// 该指标的固定坐标上限；0 = 由数据自适应
double MGMetricFixedMax(MGMetric m);

BOOL MGMetricFromKey(NSString *key, MGMetric *out);

NS_ASSUME_NONNULL_END
