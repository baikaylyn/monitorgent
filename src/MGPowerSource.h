//
//  MGPowerSource.h
//  MonitorGent
//
//  电路 / 接口两页的数据模型：
//  - MGPowerSourceInfo 来自 IOKit AppleSmartBattery（适配器、端口输出、PD 控制器、供电角色）
//  - MGInterfaceInfo  来自 system_profiler（雷电 / USB4、USB 设备树），低频缓存
//

#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MGPowerRole) {
    MGPowerRoleUnknown = 0,
    MGPowerRoleSink = 1,
    MGPowerRoleSource = 2,
};

/// AppleSmartBattery.PowerOutDetails 中的一个 USB-C / MagSafe 端口
@interface MGPowerPortInfo : NSObject
@property (nonatomic) NSInteger portIndex;          // 1-based
@property (nonatomic, copy) NSString *name;         // USB-C @1 / USB-C @2 / 电源口
@property (nonatomic) double watts;                 // 端口对外输出功率 W（来自 Watts/FilteredPower）
@property (nonatomic) double currentA;
@property (nonatomic) double voltageV;
@property (nonatomic) double configuredVoltageV;
@property (nonatomic) double configuredCurrentA;
@property (nonatomic) double pdPowerW;              // PDPowermW
@property (nonatomic) double vconnW;
@property (nonatomic) NSInteger fetStatus;
@property (nonatomic) double maxPowerW;
@property (nonatomic) NSInteger npdos;
@property (nonatomic) NSInteger portMode;
@property (nonatomic) MGPowerRole role;             // FedPortPowerRole 解析后的角色
@property (nonatomic) NSInteger rawPowerRole;       // FedPortPowerRole 原始值
@property (nonatomic) BOOL externalConnected;       // FedExternalConnected
@property (nonatomic) BOOL reversePower;            // 本端口判定为反向供电
@property (nonatomic, copy) NSString *roleText;     // Sink / Source / 未知
@property (nonatomic) NSInteger attachCount;
@property (nonatomic) NSInteger detachCount;
// 保护 / 角色交换计数
@property (nonatomic) NSInteger pwrRoleSwapCount;
@property (nonatomic) NSInteger pwrRoleSwapFailCount;
@property (nonatomic) NSInteger dataRoleSwapCount;
@property (nonatomic) NSInteger dataRoleSwapFailCount;
@property (nonatomic) NSInteger fetEnableFailCount;
@property (nonatomic) NSInteger hvRecoveryCount;
@property (nonatomic) NSInteger hardResetCount;
@property (nonatomic) NSInteger shortDetectCount;
@end

/// 来自 AppleSmartBattery 的一整套电路数据
@interface MGPowerSourceInfo : NSObject
@property (nonatomic) BOOL available;
@property (nonatomic) NSInteger adapterWatts;
@property (nonatomic) NSInteger adapterMaxWatts;
@property (nonatomic, copy) NSString *adapterDesc;
@property (nonatomic) NSInteger adapterFamilyCode;
@property (nonatomic) double negotiatedVoltageV;
@property (nonatomic) double negotiatedCurrentA;
@property (nonatomic, copy) NSArray<NSNumber *> *pdMenuVoltages;   // V
@property (nonatomic) double systemPowerInW;
@property (nonatomic) double systemVoltageV;
@property (nonatomic) double systemCurrentA;
@property (nonatomic) double systemLoadW;
@property (nonatomic) double batteryPowerW;        // 正=充入，负=放出
@property (nonatomic, copy) NSArray<MGPowerPortInfo *> *ports;
@property (nonatomic) BOOL reversePowerActive;
@property (nonatomic, copy) NSArray<MGPowerPortInfo *> *reversePorts;
/// 所有端口电源角色串联，例如 "Sink / Sink / Sink"
@property (nonatomic, copy) NSString *roleSummary;
@property (nonatomic) NSInteger totalPwrRoleSwapCount;
@property (nonatomic) NSInteger totalPwrRoleSwapFailCount;
@property (nonatomic) NSInteger totalDataRoleSwapCount;
@property (nonatomic) NSInteger totalFetEnableFailCount;
@property (nonatomic) NSInteger totalHvRecoveryCount;
@property (nonatomic) NSInteger totalHardResetCount;
@property (nonatomic) NSInteger totalShortDetectCount;
/// 端口保护计数是否异常（任一保护计数 > 0）
@property (nonatomic) BOOL protectionAbnormal;
/// 用于状态去重与事件描述：所有反向供电端口的稳定 key，例如 "1,2"
@property (nonatomic, copy) NSString *reverseSignature;
@end

#pragma mark - 接口（雷电 / USB）

@interface MGThunderboltPortInfo : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *receptacleID;
@property (nonatomic, copy) NSString *speed;
@property (nonatomic, copy) NSString *status;
@property (nonatomic) BOOL connected;
@end

@interface MGUSBDeviceInfo : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *manufacturer;
@property (nonatomic, copy) NSString *vendorID;
@property (nonatomic, copy) NSString *productID;
@property (nonatomic, copy) NSString *speedText;
@property (nonatomic) double speedMbps;
@property (nonatomic) NSInteger busPowerMA;
@property (nonatomic) NSInteger busPowerUsedMA;
@property (nonatomic) NSInteger depth;
@property (nonatomic) BOOL isHub;
@end

/// system_profiler 慢采样结果（默认 5 秒缓存）
@interface MGInterfaceInfo : NSObject
@property (nonatomic) BOOL available;
@property (nonatomic, copy) NSArray<MGThunderboltPortInfo *> *thunderboltPorts;
@property (nonatomic, copy) NSArray<MGUSBDeviceInfo *> *usbDevices;   // 扁平化，含 Hub 与末端设备
@property (nonatomic, copy) NSString *docksSummary;                   // 例如 "USB3.2 Hub + USB2.1 Hub"
@property (nonatomic) NSInteger usbHubCount;
@property (nonatomic, copy) NSString *updatedText;
@end

@interface MGPowerSource : NSObject

/// 从 AppleSmartBattery 的属性字典解析（与电池读数共用同一次 IOKit 读取）
+ (MGPowerSourceInfo *)parseSmartBatteryProperties:(CFDictionaryRef _Nullable)props;

/// 独立读取一次 AppleSmartBattery（CLI 自检 / 渲染用）
+ (MGPowerSourceInfo *)readPowerSource;

/// 慢采集接口信息（system_profiler，约 130 ms；调用方放到后台队列）
+ (MGInterfaceInfo *)readInterfaceInfo;

/// 构造一份固定的反向供电测试样例（自检 / 离屏渲染用，不读真实硬件）
+ (MGPowerSourceInfo *)fixtureReversePower;
+ (MGPowerSourceInfo *)fixtureNormal;

@end

NS_ASSUME_NONNULL_END
