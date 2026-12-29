//
//  MGPanelViewInternal.h
//  MonitorGent
//
//  只在实现文件之间共享：实例变量、跨页复用的辅助方法。
//  对外接口仍在 MGPanelView.h；五个页面各自在 +Page.m 里实现，都导入本文件。
//

#import "MGPanelView.h"
#import "MGTheme.h"
#import "MGDraw.h"

NS_ASSUME_NONNULL_BEGIN

@interface MGPanelView () {
    NSRect _tabRects[MGPageCount];

    // 动效
    NSTimer *_animTimer;
    id _displayLink;          // macOS 14+ 的 CADisplayLink，和屏幕刷新同步
    BOOL _animating;
    CGFloat _reveal;        // 弹出时 0→1
    CGFloat _pageReveal;    // 切页时 0→1
    CGFloat _pulse;         // 0…1 循环，用于末端呼吸点
    NSMutableDictionary<NSString *, NSNumber *> *_eased;   // 数值缓动缓存

    // 悬停
    NSTrackingArea *_tracking;
    NSInteger _hoverTab;
    NSInteger _hoverRow;
    NSUInteger _idleTick;
    CFTimeInterval _lastActiveTick;   // 最近一次有动画的帧时间，空闲 0.35s 后停掉 display link
    NSUInteger _tempRowLimit;   // 逐点温度最多显示几行；由 maxHeight 动态收敛
    NSUInteger _cpuRowLimit;   // CPU 占用排行最多显示几行；由 maxHeight 动态收敛

    // 卡片悬停展开：鼠标停在哪张卡上，就把那张卡的详情行摊开。
    // _cardRects/_cardTints 每帧布局时重建，命中测试用的就是上一帧的真实坐标。
    NSMutableDictionary<NSString *, NSValue *> *_cardRects;
    NSMutableDictionary<NSString *, NSColor *> *_cardTints;
    NSString *_hoverCardKey;
    CGFloat _hoverDetailT;      // 详情行的淡入进度 0→1（只影响透明度，不参与布局）

    // 「历史」页的时间范围 chip（每帧登记，mouseDown 命中用）
    MGHistoryRange _historyRange;
    NSRect _rangeRects[MGHistoryRangeCount];

    // 「历史」页六张曲线卡各自的指标槽位（点卡片轮换，只在内存里记，不写配置）
    MGMetric _slotMetric[6];
    BOOL _slotReady;
    NSRect _metricRects[6];
    NSRect _curveRects[6];          // 六张曲线卡的绘图区（hover 读数命中用）
    NSRect _heatBarsRect;           // 「近 7 天」七根柱子的总区域
    CGFloat _heatCellW;             // 单根柱宽（含间距计算用）
    NSRect _clearRect;              // 页脚「清空历史」按钮
    NSRect _alertRect;              // 顶部告警条（点一下跳历史页）
    NSRect _fanModeRects[3];        // 风扇页调速档位（系统自动 / 手动定速 / 温控曲线）
    NSRect _fanSliderRect;          // 风扇页手动定速滑块
    NSRect _fanQuickRects[4];       // 手动定速快捷档：25/50/75/100%
    NSRect _fanPresetRects[4];      // 温控曲线 4 套预设：静音/均衡/游戏散热/激进
    NSRect _fanCurvePlotRect;       // 温控曲线绘图区（节点拖拽命中）
    NSInteger _fanDragPointIndex;   // 正在拖的曲线节点（-1 = 没在拖）
    NSRect _fanInstallRect;         // 风扇页「安装调速组件」按钮
    NSRect _fanHandbackRect;        // 风扇页「恢复系统控制」按钮
    BOOL _fanSliderDragging;        // 正在拖滑块
    NSRect _compareRect;            // 「对比上周」开关（仅 7 天档）
    BOOL _compareOn;

    // 连续动效
    CGFloat _fanAngle[kMGMaxFans];   // 风扇页：每台风扇累计转过的角度（度），按各自 RPM 推进
    CGFloat _scrollPhase;      // 趋势图滚动（已停用，保留字段兼容）
    BOOL _easeMoving;          // 本帧数值缓动尚未收敛：需要继续驱动重绘
    CGFloat _pillX, _pillV;    // 页签指示器弹簧
    BOOL _pillReady;
    NSInteger _pillRow;        // 当前页签所在行（0 = 原有页，1 = 电路/接口）
    CGFloat _heroPrev, _heroCur, _heroT;   // 主数值上下滑动
    CGFloat _slideDir;                     // 切页方向：+1 向右、-1 向左
    NSPoint _mousePoint;                   // 鼠标位置（镜面高光跟随）
    NSPoint _specPoint;                    // 高光当前位置（缓动跟随鼠标）
    BOOL _hasMouse;
    BOOL _heroReady;
    CFTimeInterval _lastTick;
}

// 可见页列表（按 MGPage 顺序）：页签绘制、悬停、点击都按它遍历
- (NSArray<NSNumber *> *)orderedVisiblePages;

/// 空闲停表后由新样本 / 悬停 / 切页唤醒动画驱动
- (void)wakeAnimDriver;

// 卡片悬停：页面布局时登记矩形、取展开高度、画详情单元格（实现都在 MGPanelView.m）
- (BOOL)isCardHovered:(NSString *)key;
- (CGFloat)hoverExtraForCard:(NSString *)key cells:(NSInteger)cells;
- (void)registerCard:(NSString *)key rect:(NSRect)rect tint:(NSColor *)tint;
- (void)drawDetailCells:(NSArray<NSArray *> *)cells
                 bottom:(CGFloat)bottom
                    x0:(CGFloat)x0
                 width:(CGFloat)w
                 alpha:(CGFloat)alpha;

@end

/// 「历史」页曲线卡的指标槽位：slot 内第 idx 个候选指标；越界返回 MGMetricCount。
/// 实现在 MGPanelView+History.m（mouseDown 点击轮换要用）。
MGMetric MGHistorySlotMetric(int slot, int idx);

/// 只给离屏渲染用：把「对比上周」开关摆到指定状态（线上靠点击切）
@interface MGPanelView (HistoryFixture)
- (void)setCompareEnabledForFixture:(BOOL)on;
/// 只给离屏渲染用：把鼠标摆到第 slot 张曲线卡图上，好在截图里看到 hover 读数
- (void)hoverFixtureChartInSlot:(int)slot;
/// 只给离屏渲染用：把鼠标摆到「近 7 天」第 idx 根柱子上
- (void)hoverFixtureHeatBar:(int)idx;
@end

/// 五页布局：各自从 y 往下排，返回排完后的 y；draw=NO 只量高度不画。
/// 声明放在分类接口里而不是类扩展，是为了让「实现写在 +Page.m」不触发
/// 主实现缺方法 / 分类重复实现两条告警。
@interface MGPanelView (MGPageLayout)

- (CGFloat)layoutOverviewAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                          s:(MGSnapshot *)s draw:(BOOL)draw;
- (CGFloat)layoutMemoryAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                        s:(MGSnapshot *)s draw:(BOOL)draw;
- (CGFloat)layoutBatteryAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                         s:(MGSnapshot *)s draw:(BOOL)draw;
- (CGFloat)layoutIOAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                    s:(MGSnapshot *)s draw:(BOOL)draw;
- (CGFloat)layoutSensorsAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                         s:(MGSnapshot *)s draw:(BOOL)draw;
- (CGFloat)layoutHistoryAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                         s:(MGSnapshot *)s draw:(BOOL)draw;
- (CGFloat)layoutFanAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                     s:(MGSnapshot *)s draw:(BOOL)draw;
- (CGFloat)layoutCircuitAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                         s:(MGSnapshot *)s draw:(BOOL)draw;
- (CGFloat)layoutPortsAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                      s:(MGSnapshot *)s draw:(BOOL)draw;

@end

NS_ASSUME_NONNULL_END
