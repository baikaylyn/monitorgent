//
//  MGBLEBattery.h
//  MonitorGent
//
//  BLE HID 外设（鼠标/键盘/手柄等）电量补充读取：
//  这类设备通过 GATT Battery Service(0x180F)/Battery Level(0x2A19) 上报电量，
//  系统蓝牙面板能看到，但 IOBluetoothDevice 的 batteryPercent* 私有字段只对
//  AirPods 类多电芯设备有效。这里用 CoreBluetooth 连接“系统已连接的、带 180F
//  服务的外设”，读取 2A19 后按设备名提供给蓝牙列表，仅本机展示、不上传。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface MGBLEBatteryMonitor : NSObject

+ (instancetype)shared;

/// 任一外设电量值首次读到或发生变化时在主线程回调（用于让 UI 立刻刷新，不等轮询）
@property (nonatomic, copy, nullable) void (^onBatteryChange)(void);

/// 启动（首次会创建 CBCentralManager，可能触发系统蓝牙权限提示）
- (void)start;
/// 重新检查系统已连接且带 Battery Service 的 BLE 外设，必要时补连/按冷却周期重读
- (void)refreshNow;
/// 立刻重读所有已连接外设的电量（打开面板时用，忽略冷却周期）
- (void)refreshNowForceRead:(BOOL)forceRead;
/// 按设备名查询电量（0–100）；未知返回 -1。大小写、首尾空白与零宽字符不敏感
- (int)batteryPercentForName:(NSString *)name;
/// 当前系统已连接、带 Battery Service 的 BLE 外设快照
/// 每项：@{@"id": identifier, @"name": 原始名, @"percent": @(-1…100)}
- (NSArray<NSDictionary<NSString *, id> *> *)connectedPeripheralsSnapshot;

@end

NS_ASSUME_NONNULL_END