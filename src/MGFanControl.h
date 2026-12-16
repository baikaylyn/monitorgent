//
//  MGFanControl.h
//  MonitorGent
//
//  风扇调速的「逻辑层」——只算，不写。
//
//  为什么先有逻辑层：写 SMC 的代码没有真机就没法验，但目标值钳制、温度曲线换算、
//  模式状态机这些纯计算完全可以先写死、先测透。等有风扇的机器接进来，只需要把
//  算好的目标转速交给执行层，风险面被压到最小。
//
//  0.24.0 现状：
//  · 目标转速计算、曲线插值、钳制  —— 已实现，自检覆盖
//  · 写 SMC / root helper           —— 未实现（executorAvailable 恒 NO）
//  · dry-run 日志                    —— 已实现：只打印「将会写什么」，不落地
//

#import <Foundation/Foundation.h>
#import "MGTypes.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MGFanMode) {
    MGFanModeAuto = 0,    // 系统自动（默认）
    MGFanModeManual,      // 手动定速（按百分比）
    MGFanModeCurve,       // 温控曲线（按温度映射到百分比）
};

/// 曲线上的一个点：温度 °C → 转速百分比
typedef struct {
    double temp;
    double percent;
} MGFanCurvePoint;

/// 4 套温控曲线预设（移植自朋友的 feat/fan-control）
typedef NS_ENUM(NSInteger, MGFanPreset) {
    MGFanPresetSilent = 0,
    MGFanPresetBalanced,
    MGFanPresetCooling,
    MGFanPresetTurbo,
    MGFanPresetCount
};

#define kMGFanCurvePoints 5

@interface MGFanControl : NSObject

+ (instancetype)shared;

/// 能不能真的写 SMC：特权组件已安装且 ping 通了才为 YES
@property (nonatomic, readonly) BOOL executorAvailable;
/// 用户是否在右键菜单里打开了「实验功能」（默认关）
@property (nonatomic, readonly) BOOL experimentalEnabled;

/// 当前模式与手动百分比（写 NSUserDefaults，重开保留）
@property (nonatomic) MGFanMode mode;
@property (nonatomic) double manualPercent;

/// 经热惯性 EMA 平滑后的 SoC 均温 / 经降温滞回滤波后驱动曲线的温度（°C；不可用为 NAN）
@property (nonatomic, readonly) double socTemp;
@property (nonatomic, readonly) double controlTemp;

#pragma mark - 温控曲线（5 点可编辑 + 4 套预设）

/// 当前曲线（5 点，按温度递增）
- (NSArray<NSValue *> *)curvePoints;
- (MGFanCurvePoint)curvePointAtIndex:(NSInteger)index;
/// 拖动节点：温度被相邻点夹住、百分比取整到 5%；commit=YES 时存盘并立即生效
- (void)setCurvePoint:(MGFanCurvePoint)pt atIndex:(NSInteger)index commit:(BOOL)commit;
/// 按当前温度算曲线百分比（用当前可编辑曲线，不是写死的默认曲线）
- (double)curvePercentForTemperature:(double)temp;
- (void)applyPreset:(MGFanPreset)preset;
/// 当前曲线等于哪个预设；手动改过则为 -1
- (NSInteger)matchedPresetIndex;
+ (NSString *)titleForPreset:(MGFanPreset)preset;
+ (NSArray<NSValue *> *)curveForPreset:(MGFanPreset)preset;

/// 手动定速：设置百分比并立即生效（快捷档 / 松开滑块）
- (void)applyManualPercent:(double)percent;

/// 用户切到手动 / 曲线时记一条「已接管」事件
- (void)noteModeEvent:(MGFanMode)mode;

/// 最近一条事件（接管 / 交还 / 高温回退 / 除尘），风扇页页脚直接显示它。
/// nil = 这次运行还没发生过任何状态变化。
@property (nonatomic, readonly, nullable, copy) NSString *lastEventText;

/// 交还系统控制：mode 回 auto、记事件，执行层可用时同时把所有 F{i}Md 写回 0（系统自动）。
- (void)handbackToSystemWithReason:(NSString *)reason;

#pragma mark - 执行层（0.26.0 起：root 特权组件 + 写 SMC）

/// 特权组件在系统里的固定位置
+ (NSString *)helperInstallPath;
+ (NSString *)helperPlistPath;

/// 重新确认组件在不在、能不能连上（异步）。状态变化会触发 onStateChanged。
- (void)refreshExecutorAvailabilityWithCompletion:(nullable void (^)(BOOL available))completion;
/// 一键安装特权组件：弹管理员密码 → 拷组件 + LaunchDaemon → 启动 → 重新确认可用性
- (void)installHelperWithCompletion:(void (^)(BOOL ok, NSString *message))completion;

/// 每次采样调一次：按当前模式算目标转速并写进 SMC；高温（≥96 °C）自动交还
- (void)applySnapshot:(MGSnapshot *)snapshot;

/// 状态（可用性 / 模式 / 出错）变化时回主线程通知界面
@property (nonatomic, copy, nullable) void (^onStateChanged)(void);

/// 最近一次执行层报错（给面板状态行用）；nil = 正常
@property (nonatomic, readonly, nullable, copy) NSString *lastExecutorError;

/// 除尘：短时间把风扇拉到上限再恢复原模式（3–30 秒，默认 10 秒）。
/// 执行层不可用时只记事件、只走 dry-run，返回 YES 表示「已排程」，不代表真的转了。
- (BOOL)startDustBurst:(NSTimeInterval)seconds;
@property (nonatomic, readonly) BOOL dustActive;

/// 默认曲线：50°C 起转、95°C 全速
+ (NSArray<NSValue *> *)defaultCurve;
/// 曲线插值：给定温度返回 0–100 的百分比（线性，超出端点取端点值）
+ (double)percentForTemperature:(double)tempC curve:(NSArray<NSValue *> *)curve;
/// 把百分比钳到 0–100
+ (double)clampPercent:(double)percent;
/// 百分比 → 该风扇的 RPM，结果钳在 [minRPM, maxRPM] 之间
+ (double)rpmForPercent:(double)percent minRPM:(double)minRPM maxRPM:(double)maxRPM;

/// 给定当前快照，算出「如果要写，会写多少」——纯计算，不改任何状态
- (double)targetRPMForFan:(int)index snapshot:(MGSnapshot *)snapshot
                curveTemp:(double)tempC;

/// dry-run 一行日志；没打开实验功能时也返回字符串，但调用方不应写盘
- (NSString *)dryRunLineForFan:(int)index snapshot:(MGSnapshot *)snapshot
                     curveTemp:(double)tempC;

/// 给朋友机器用的只读诊断报告（纯文本，可直接贴回来）
+ (NSString *)diagnosticReportForSnapshot:(MGSnapshot *)snapshot
                                   model:(nullable NSString *)model
                                    chip:(nullable NSString *)chip;

+ (BOOL)runSelfTest;

@end

#pragma mark - 诊断采集（实验版用）

/// 把每次采样的风扇/温度/功耗按时间记成 CSV，给有风扇机器的测试者跑几分钟再发回来。
/// 目的很具体：
///   1. 验证 F{i}Ac 会不会跟着 F{i}Tg 走（跟随延迟多少）
///   2. 验证 F{i}Mn/Mx 确实是我们以为的物理范围
///   3. 验证「写入后不刷新会不会自己回自动」——这决定兜底设计成不成立
@interface MGFanProbe : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly, getter=isRecording) BOOL recording;
/// 本次记录的 CSV 路径（未记录时为 nil）
@property (nonatomic, readonly, nullable) NSString *currentPath;
/// 记录目录：~/Library/Application Support/MonitorGent/fan-probe/
@property (nonatomic, readonly) NSString *directory;

/// 开始记录，seconds 后自动停（0 = 用手动停）
- (void)startRecording:(NSTimeInterval)seconds;
- (void)stopRecording;
/// 每次采样调一次；没在记录就什么也不做
- (void)appendSnapshot:(MGSnapshot *)snapshot;

/// 列出已记录的文件（按时间新→旧）
- (NSArray<NSString *> *)recordedFiles;

@end

NS_ASSUME_NONNULL_END