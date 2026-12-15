//
//  MGRegistry.m
//  MonitorGent
//

#import "MGRegistry.h"
#include <math.h>

static NSString *const kMGKeys[MGMetricCount] = {
    @"power", @"cputemp", @"cpuload", @"memused", @"mempressure",
    @"netdown", @"netup", @"diskread", @"diskwrite",
    @"battery", @"batterytemp", @"batteryhealth", @"gpu", @"fanrpm",
};

static NSString *const kMGTitles[MGMetricCount] = {
    @"整机功率", @"CPU 温度", @"CPU 占用", @"内存占用", @"内存压力",
    @"网络下行", @"网络上行", @"磁盘读取", @"磁盘写入",
    @"电池电量", @"电池温度", @"电池健康", @"GPU 占用", @"风扇转速",
};

static NSString *const kMGUnits[MGMetricCount] = {
    @"W", @"°C", @"%", @"%", @"%",
    @"B/s", @"B/s", @"B/s", @"B/s",
    @"%", @"°C", @"%", @"%", @"RPM",
};

NSString *MGMetricKey(MGMetric m) {
    if (m < 0 || m >= MGMetricCount) return @"";
    return kMGKeys[m];
}

NSString *MGMetricTitle(MGMetric m) {
    if (m < 0 || m >= MGMetricCount) return @"";
    return kMGTitles[m];
}

NSString *MGMetricUnit(MGMetric m) {
    if (m < 0 || m >= MGMetricCount) return @"";
    return kMGUnits[m];
}

/// 速率用 1024 进制的短写法；不用 MGDraw 里的版本，是为了让注册表不依赖绘制层
static NSString *MGRateText(double bytesPerSec) {
    if (isnan(bytesPerSec) || bytesPerSec < 0) return @"—";
    double b = bytesPerSec;
    if (b < 1024) return [NSString stringWithFormat:@"%.0f B/s", b];
    if (b < 1024 * 1024) return [NSString stringWithFormat:@"%.1f KB/s", b / 1024.0];
    if (b < 1024.0 * 1024 * 1024) return [NSString stringWithFormat:@"%.1f MB/s", b / 1048576.0];
    return [NSString stringWithFormat:@"%.2f GB/s", b / 1073741824.0];
}

double MGMetricValue(MGMetric m, MGSnapshot *s) {
    if (!s) return NAN;
    switch (m) {
        case MGMetricPower:
            return s.power.wallW;

        case MGMetricCPUTemp: {
            double p = s.tempStats.group[0].count ? s.tempStats.group[0].avg : s.temps.cpuP;
            double e = s.tempStats.group[1].count ? s.tempStats.group[1].avg : s.temps.cpuE;
            if (isnan(p)) return e;
            if (isnan(e)) return p;
            return MAX(p, e);
        }
        case MGMetricCPULoad:
            return isnan(s.cpu.total) ? NAN : s.cpu.total * 100.0;

        case MGMetricMemoryUsed:
            return s.memory.total ? (double)s.memory.used / (double)s.memory.total * 100.0 : NAN;
        case MGMetricMemoryPressure:
            return isnan(s.memory.pressurePct) ? NAN : s.memory.pressurePct * 100.0;

        case MGMetricNetDown:  return s.net.downBps;
        case MGMetricNetUp:    return s.net.upBps;
        case MGMetricDiskRead: return s.disk.readBps;
        case MGMetricDiskWrite:return s.disk.writeBps;

        case MGMetricBattery:
            return s.battery.percent < 0 ? NAN : (double)s.battery.percent;
        case MGMetricBatteryTemp:
            return isnan(s.battery.temperatureC) ? s.temps.battery : s.battery.temperatureC;
        case MGMetricBatteryHealth:
            return s.battery.healthPercent;

        case MGMetricGPU:
            return s.gpuUtil < 0 ? NAN : s.gpuUtil * 100.0;

        case MGMetricFanRPM:
            // 无风扇机型（FNum = 0）没有值，如实给 NAN，不要编 0
            if (s.fans.count <= 0) return NAN;
            return s.fans.fan[0].actualRPM;

        default:
            return NAN;
    }
}

NSString *MGMetricFormat(MGMetric m, double v) {
    if (isnan(v)) return @"—";
    switch (m) {
        case MGMetricPower:
            return [NSString stringWithFormat:@"%.1f W", v];
        case MGMetricCPUTemp:
        case MGMetricBatteryTemp:
            return [NSString stringWithFormat:@"%.1f °C", v];
        case MGMetricFanRPM:
            return [NSString stringWithFormat:@"%.0f RPM", v];
        case MGMetricNetDown:
        case MGMetricNetUp:
        case MGMetricDiskRead:
        case MGMetricDiskWrite:
            return MGRateText(v);
        default:
            return [NSString stringWithFormat:@"%.0f%%", v];
    }
}

double MGMetricFixedMax(MGMetric m) {
    switch (m) {
        case MGMetricCPULoad:
        case MGMetricMemoryUsed:
        case MGMetricMemoryPressure:
        case MGMetricBattery:
        case MGMetricBatteryHealth:
        case MGMetricGPU:
            return 100.0;
        default:
            return 0;   // 自适应
    }
}

BOOL MGMetricFromKey(NSString *key, MGMetric *out) {
    if (!key.length) return NO;
    for (int i = 0; i < MGMetricCount; i++) {
        if ([kMGKeys[i] isEqualToString:key]) {
            if (out) *out = (MGMetric)i;
            return YES;
        }
    }
    return NO;
}
