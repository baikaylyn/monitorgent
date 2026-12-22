//
//  MGBluetooth.h
//  MonitorGent
//
//  蓝牙设备识别与电量：通过 IOBluetooth 读取已配对且当前连接的设备，
//  电量取自系统蓝牙设备对象（仅部分设备会上报，读不到就显示 —，不编造）。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MGBluetoothState) {
    MGBluetoothStateUnknown = 0,   // 尚未读取
    MGBluetoothStateNoController,  // 本机没有蓝牙控制器
    MGBluetoothStateOff,           // 蓝牙已关闭
    MGBluetoothStateOn,            // 蓝牙可用
};

@interface MGBluetoothDevice : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *address;
@property (nonatomic, copy) NSString *kind;      // 耳机 / 鼠标 / 键盘 / 音箱 …
@property (nonatomic, copy) NSString *symbol;    // SF Symbol 名
@property (nonatomic) BOOL connected;
@property (nonatomic) int batteryCombined;       // -1 = 未上报
@property (nonatomic) int batteryLeft;
@property (nonatomic) int batteryRight;
@property (nonatomic) int batteryCase;
@end

@interface MGBluetoothMonitor : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) MGBluetoothState state;
/// 当前已连接的设备（按名称排序）；未连接的不展示在面板
@property (nonatomic, readonly, copy) NSArray<MGBluetoothDevice *> *devices;
/// 已配对设备总数（含未连接），用于空状态提示
@property (nonatomic, readonly) NSInteger pairedCount;
@property (nonatomic, readonly) BOOL loaded;

/// 低电量提醒开关与阈值（持久化在 NSUserDefaults）；阈值 1–99%，默认 20%
+ (BOOL)lowBatteryAlertsEnabled;
+ (int)lowBatteryThreshold;
+ (void)setLowBatteryAlertsEnabled:(BOOL)on;
+ (void)setLowBatteryThreshold:(int)pct;

/// 已连接设备电量低（≤ 阈值，回充到超过阈值 +5% 或断开重连后重新布防）时回调；仅在主线程触发
@property (nonatomic, copy, nullable) void (^onLowBatteryAlert)(MGBluetoothDevice *device,
                                                               NSString *detail, int pct);

/// 设备列表 / 电量发生变化时在主线程回调（用于打开面板时即时刷新，不等下一秒采样）
@property (nonatomic, copy, nullable) void (^onDevicesChanged)(void);

/// 启动 5 秒周期的后台刷新（首次会同步读一次）
- (void)start;
- (void)refreshNow;
/// 立即重读已连接 BLE 外设电量并刷新设备列表（打开面板时调用）
- (void)refreshNowForceBattery;

/// 右键菜单改了提醒开关/阈值后调用：清空「本轮已提醒」并按新阈值立即重评当前设备
- (void)reloadLowBatterySettings;

@end

NS_ASSUME_NONNULL_END
