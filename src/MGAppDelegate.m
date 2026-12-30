//
//  MGAppDelegate.m
//  MonitorGent
//

#import "MGAppDelegate.h"
#import "MGPanelView.h"
#import "MGStatusIcon.h"
#import "MGProcWatch.h"
#import "MGUpdate.h"
#import "MGFanControl.h"
#import "MGToast.h"
#import <UserNotifications/UserNotifications.h>
#import "MGMenuPanel.h"
#import "MGTheme.h"
#import <ServiceManagement/ServiceManagement.h>
#include <unistd.h>
#include <math.h>

static NSString *const kMGModeKey     = @"MGStatusMode";
static NSString *const kMGExtraKey    = @"MGStatusExtra";     // 旧版单选项（兼容迁移用）
static NSString *const kMGExtraMaskKey = @"MGStatusExtrasMask"; // 可多选副读数位掩码（bit = 1 << (extra-1)）
static const int kMGMaxStatusExtras = 4;                        // 菜单栏最多同时显示的附加项数
static NSString *const kMGIntervalKey = @"MGRefreshInterval";
static NSString *const kMGIconColorCustomKey = @"MGStatusIconColorCustom";
static NSString *const kMGIconColorValueKey  = @"MGStatusIconColorValue";
static NSString *const kMGTextColorCustomKey = @"MGStatusTextColorCustom";
static NSString *const kMGTextColorValueKey  = @"MGStatusTextColorValue";

typedef NS_ENUM(NSInteger, MGAppearance) {
    MGAppearanceSystem = 0,
    MGAppearanceLight,
    MGAppearanceDark,
};

typedef NS_ENUM(NSInteger, MGStyle) {
    MGStyleGlass = 0,
    MGStyleSolid,
    MGStyleInk,         // A 轻墨托底：58% 深墨 + 1px 亮边
    MGStyleCard,        // B 卡片托底：面板透明 + 卡片 58% 深底
    MGStyleMist,        // C 轻雾玻璃：深墨 + 背景模糊 + 1px 亮边
};

static BOOL MGStyleIsTransparent(MGStyle style) {
    return style == MGStyleInk || style == MGStyleCard || style == MGStyleMist;
}

typedef NS_ENUM(NSInteger, MGStatusMode) {
    MGStatusModeMemoryUsed = 0,   // 内存占用 %（默认，和压力胶囊图标同属内存语义）
    MGStatusModeMemoryPressure,   // 内存压力 %
    MGStatusModePower,
    MGStatusModeTemp,
    MGStatusModeIconOnly,
    MGStatusModeSystemCharge,   // 系统电量 %（CurrentCapacity，与系统设置一致）
    MGStatusModeHardwareCharge, // 硬件电量 %（电芯 raw 容量比）
    MGStatusModeFanRPM,         // 风扇转速（无风扇机型不可选）
};

/// 压力胶囊右侧的副读数：分隔线后可跟温度计读数，也可跟任意纯文字读数
typedef NS_ENUM(NSInteger, MGStatusExtra) {
    MGStatusExtraNone = 0,            // 只有压力胶囊 + 主读数
    MGStatusExtraCPUTemp = 1,         // 温度计 + CPU 温度
    MGStatusExtraBatteryTemp = 2,     // 温度计 + 电池温度（默认，用户重点关注）
    MGStatusExtraGPUTemp = 3,         // 温度计 + GPU 温度
    MGStatusExtraMemoryTemp = 4,      // 温度计 + 内存温度
    MGStatusExtraSSDTemp = 5,         // 温度计 + SSD 温度
    MGStatusExtraPower = 6,           // 整机功率 W
    MGStatusExtraFanRPM = 7,          // 风扇转速
    MGStatusExtraMemoryUsed = 8,      // 内存占用 %
    MGStatusExtraMemoryPressure = 9,  // 内存压力 %
    MGStatusExtraLoad = 10,           // 系统负载（1 分钟）
    MGStatusExtraNet = 11,            // 网络速率（较大的一侧）
};

static NSString *MGStatusExtraTitle(MGStatusExtra e);
static NSInteger MGStatusExtraBit(MGStatusExtra e) {
    return (e >= MGStatusExtraCPUTemp && e <= MGStatusExtraNet) ? (1 << ((int)e - 1)) : 0;
}
static int MGPopCount(NSInteger v) {
    int n = 0; while (v) { n += (int)(v & 1); v >>= 1; } return n;
}

#pragma mark - 菜单栏自定义颜色

static void MGGetSRGB(NSColor *color, CGFloat *r, CGFloat *g, CGFloat *b, CGFloat *a) {
    *r = *g = *b = *a = 1.0;
    NSColor *c = [color colorUsingColorSpace:[NSColorSpace sRGBColorSpace]] ?: color;
    if (c) [c getRed:r green:g blue:b alpha:a];
}

static NSDictionary *MGColorStoreDict(NSColor *color) {
    if (!color) return nil;
    CGFloat r, g, b, a;
    MGGetSRGB(color, &r, &g, &b, &a);
    return @{@"r": @(r), @"g": @(g), @"b": @(b), @"a": @(a)};
}

static NSColor *MGColorFromStoreDict(id obj) {
    if (![obj isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *d = obj;
    if (![d[@"r"] isKindOfClass:[NSNumber class]] || ![d[@"g"] isKindOfClass:[NSNumber class]] ||
        ![d[@"b"] isKindOfClass:[NSNumber class]]) return nil;
    CGFloat a = [d[@"a"] isKindOfClass:[NSNumber class]] ? [d[@"a"] doubleValue] : 1.0;
    return [NSColor colorWithSRGBRed:[d[@"r"] doubleValue] green:[d[@"g"] doubleValue]
                                 blue:[d[@"b"] doubleValue] alpha:MAX(0.0, MIN(1.0, a))];
}

static BOOL MGColorsClose(NSColor *a, NSColor *b) {
    if (!a || !b) return NO;
    CGFloat r1, g1, b1, a1, r2, g2, b2, a2;
    MGGetSRGB(a, &r1, &g1, &b1, &a1);
    MGGetSRGB(b, &r2, &g2, &b2, &a2);
    return fabs(r1 - r2) < 0.015 && fabs(g1 - g2) < 0.015 &&
           fabs(b1 - b2) < 0.015 && fabs(a1 - a2) < 0.015;
}

static NSString *MGColorHexString(NSColor *color) {
    if (!color) return nil;
    CGFloat r, g, b, a;
    MGGetSRGB(color, &r, &g, &b, &a);
    return [NSString stringWithFormat:@"#%02X%02X%02X",
            (int)lround(MAX(0.0, MIN(1.0, r)) * 255.0),
            (int)lround(MAX(0.0, MIN(1.0, g)) * 255.0),
            (int)lround(MAX(0.0, MIN(1.0, b)) * 255.0)];
}

static NSArray<NSDictionary *> *MGColorPresets(void) {
    return @[
        @{@"title": @"白色", @"color": [NSColor colorWithSRGBRed:1.00 green:1.00 blue:1.00 alpha:1.0]},
        @{@"title": @"黑色", @"color": [NSColor colorWithSRGBRed:0.08 green:0.08 blue:0.09 alpha:1.0]},
        @{@"title": @"蓝色", @"color": [NSColor colorWithSRGBRed:0.36 green:0.55 blue:1.00 alpha:1.0]},
        @{@"title": @"绿色", @"color": [NSColor colorWithSRGBRed:0.20 green:0.78 blue:0.35 alpha:1.0]},
        @{@"title": @"橙色", @"color": [NSColor colorWithSRGBRed:1.00 green:0.62 blue:0.04 alpha:1.0]},
        @{@"title": @"红色", @"color": [NSColor colorWithSRGBRed:1.00 green:0.27 blue:0.23 alpha:1.0]},
        @{@"title": @"紫色", @"color": [NSColor colorWithSRGBRed:0.75 green:0.36 blue:0.95 alpha:1.0]},
        @{@"title": @"粉色", @"color": [NSColor colorWithSRGBRed:1.00 green:0.45 blue:0.70 alpha:1.0]},
    ];
}

static NSString *MGColorPresetName(NSColor *color) {
    if (!color) return nil;
    for (NSDictionary *p in MGColorPresets()) {
        if (MGColorsClose(color, p[@"color"])) return p[@"title"];
    }
    return nil;
}

static NSString *MGColorLabel(NSColor *color) {
    return MGColorPresetName(color) ?: (MGColorHexString(color) ?: @"自定义");
}

static NSString *const kMGConfigVersionKey = @"MGConfigVersion";
static NSString *const kMGAppearanceKey = @"MGAppearance";     // 0 跟随系统 / 1 浅色 / 2 深色
static NSString *const kMGStyleKey      = @"MGStyle";          // 0 玻璃 / 1 实心 / 2 轻墨 / 3 卡片 / 4 轻雾
static NSString *const kMGIconStyleKey  = @"MGIconStyle";      // 0 胶囊液柱 / 1 空心圆环
// 隐藏的页（元素为 MGPage 的 NSNumber）。没这个 key = 全显示
static NSString *const kMGHiddenPagesKey = @"MGHiddenPages";
// 是否已经按机型自动判过一次页签（避免用户手工打开「电池」后又被他自动关掉）
static NSString *const kMGPagePrefsTouchedKey = @"MGPagePrefsTouched";

// 趋势图固定覆盖约 90 秒；点数随刷新间隔换算，间隔慢就少存点、快就多存点，窗口时长保持一致。
static const NSTimeInterval kMGHistoryWindow = 90.0;
static NSUInteger MGHistoryCapacity(NSTimeInterval interval) {
    if (interval <= 0) interval = 1.0;
    return (NSUInteger)MAX(30.0, ceil(kMGHistoryWindow / interval));
}

@implementation MGAppDelegate {
    NSStatusItem *_statusItem;
    NSPopover *_popover;
    NSView *_popoverHost;          // 透明描边样式开启时，滚动视图会临时搬到这里（无边框透明面板）
    NSPanel *_clearPanel;
    NSVisualEffectView *_clearBlurView;   // 轻雾玻璃：面板下层背景模糊
    id _panelGlobalMonitor;
    id _panelLocalMonitor;
    NSScrollView *_scrollView;
    MGPanelView *_panelView;
    NSPanel *_menuPanel;
    NSPanel *_menuFlyout;
    NSInteger _menuFlyoutKind;
    __weak MGMenuRowView *_btAlertSummaryRow;   // 右键主面板的「蓝牙电量提醒」行，改设置后就地更新摘要
    __weak MGMenuRowView *_iconColorSummaryRow;
    __weak MGMenuRowView *_textColorSummaryRow;
    BOOL _iconColorCustom;
    BOOL _textColorCustom;
    NSColor *_iconColor;
    NSColor *_textColor;
    BOOL _colorPanelIsIcon;
    id _menuGlobalMonitor;
    id _menuLocalMonitor;

    MGSampler *_sampler;
    MGSnapshot *_lastSnapshot;
    NSTimer *_samplerWatchdog;
    NSTimeInterval _samplerStartedAt;
    NSTimeInterval _samplerLastReplyAt;
    BOOL _forcePanelSync;          // 面板隐藏时跳过 UI 属性同步，打开/首帧时强制同步一次

    NSMutableArray<NSNumber *> *_powerHistory;
    NSMutableArray<NSNumber *> *_tempHistory;
    NSMutableArray<NSNumber *> *_memoryHistory;
    NSMutableArray<NSNumber *> *_cpuUserHistory;
    NSMutableArray<NSNumber *> *_cpuSystemHistory;
    NSMutableArray<NSNumber *> *_netDownHistory;
    NSMutableArray<NSNumber *> *_netUpHistory;
    NSMutableArray<NSNumber *> *_diskReadHistory;
    NSMutableArray<NSNumber *> *_diskWriteHistory;
    NSMutableDictionary<NSNumber *, NSImage *> *_iconCache;

    // 新三条链路：历史落盘 / 降频判断 / 阈值告警
    MGHistory *_history;
    MGThrottle *_throttle;
    MGAlerts *_alerts;
    BOOL _historyFetching;
    NSTimeInterval _historyFetchedAt;
    NSTimeInterval _dailyBoardFetchedAt;   // 长期档案 5 分钟刷一次就够
    MGThrottleState *_lastThrottle;      // 每帧缓一份，菜单栏红标与面板共用，别各取一次

    // 后台异常程序检测
    MGProcWatch *_procWatch;
    MGToast *_toast;
    NSString *_prevReverseSignature;
    BOOL _hasReverseState;
    NSMutableArray<NSArray<NSNumber *> *> *_tempTrail;   // (t, °C) 近 5 分钟，算整机升温

    MGStatusMode _mode;
    MGStatusExtra _extra;          // 旧版单选字段（不再用于渲染，仅保留兼容）
    NSInteger _extraMask;          // 副读数多选位掩码
    NSTimeInterval _interval;
    MGAppearance _appearance;
    MGStyle _style;
    MGGaugeStyle _iconStyle;
    NSMutableArray<NSNumber *> *_fanHistory;
    NSMutableSet<NSNumber *> *_hiddenPages;   // 用户（或机型判断）关掉的页
    BOOL _fanHandedBackForSleep;              // 睡前交还过，醒来只记日志、不自动接管
}

#pragma mark - 生命周期

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(mgMenuAppResignedActive:)
                                                 name:NSApplicationDidResignActiveNotification
                                               object:nil];

    // 风扇：合盖 / 睡眠 / 关机前交还控制权（不管现在是不是手动模式，醒了都不抢）
    NSNotificationCenter *nc = [[NSWorkspace sharedWorkspace] notificationCenter];
    [nc addObserver:self selector:@selector(systemWillSleep:)
               name:NSWorkspaceWillSleepNotification object:nil];
    [nc addObserver:self selector:@selector(systemWillSleep:)
               name:NSWorkspaceWillPowerOffNotification object:nil];
    [nc addObserver:self selector:@selector(systemWillSleep:)
               name:NSWorkspaceScreensDidSleepNotification object:nil];
    [nc addObserver:self selector:@selector(systemDidWake:)
               name:NSWorkspaceDidWakeNotification object:nil];
    // 0.9 起菜单栏组合固定为「压力胶囊 + 压力% + 电池温度计 + 温度°C」：
    // v3 强制迁移一次（v2 之前写入的值可能仍是「内存占用% + CPU 温度」，
    // 只判断 extra 是否为空不足以纠正，所以直接覆盖）。
    if ([defaults integerForKey:kMGConfigVersionKey] < 3) {
        [defaults setInteger:3 forKey:kMGConfigVersionKey];
        [defaults setInteger:MGStatusModeMemoryPressure forKey:kMGModeKey];
        [defaults setInteger:MGStatusExtraBatteryTemp forKey:kMGExtraKey];
    }
    if ([defaults integerForKey:kMGConfigVersionKey] < 1) {
        [defaults setInteger:1 forKey:kMGConfigVersionKey];
        [defaults setInteger:MGStatusModeMemoryUsed forKey:kMGModeKey];
    }
    // v4：面板默认改回「实心」。玻璃模式在真实壁纸下会被 popover 材质放大成斜向光斑，
    // 观感像渲染坏了，所以默认不再用它（右键菜单仍可切回）。
    [self setupUpdateChecker];

    if ([defaults integerForKey:kMGConfigVersionKey] < 4) {
        [defaults setInteger:4 forKey:kMGConfigVersionKey];
        [defaults setInteger:MGStyleSolid forKey:kMGStyleKey];
    }
    // v5：菜单栏工具默认开机自启，重启后不用手动再开
    BOOL enableAutostartOnLaunch = ([defaults integerForKey:kMGConfigVersionKey] < 5);
    if (enableAutostartOnLaunch) {
        [defaults setInteger:5 forKey:kMGConfigVersionKey];
    }
    // v6/v7：默认切到可读性最好的「轻雾玻璃」；右键 > 面板材质 可在 轻雾 / 轻墨 / 卡片 / 玻璃 / 实心 间切换
    if ([defaults integerForKey:kMGConfigVersionKey] < 6) {
        [defaults setInteger:6 forKey:kMGConfigVersionKey];
        [defaults setInteger:MGStyleInk forKey:kMGStyleKey];
    }
    if ([defaults integerForKey:kMGConfigVersionKey] < 7) {
        [defaults setInteger:7 forKey:kMGConfigVersionKey];
        [defaults setInteger:MGStyleMist forKey:kMGStyleKey];
    }
    // 0.7 起默认显示电池温度副读数；只在从未设置过时写入，尊重用户后续选择
    if (![defaults objectForKey:kMGExtraKey]) {
        [defaults setInteger:MGStatusExtraBatteryTemp forKey:kMGExtraKey];
    }
    _mode = (MGStatusMode)[defaults integerForKey:kMGModeKey];
    _extra = (MGStatusExtra)[defaults integerForKey:kMGExtraKey];
    // 0.26.6：副读数从单选改成多选（位掩码）。旧用户按原来的 single extra 迁移成一项
    if ([defaults objectForKey:kMGExtraMaskKey]) {
        _extraMask = [defaults integerForKey:kMGExtraMaskKey];
    } else {
        _extraMask = (_extra >= MGStatusExtraCPUTemp) ? (1 << ((int)_extra - 1)) : 0;
        [defaults setInteger:_extraMask forKey:kMGExtraMaskKey];
    }
    _appearance = (MGAppearance)[defaults integerForKey:kMGAppearanceKey];
    _style = (MGStyle)[defaults integerForKey:kMGStyleKey];
    _iconStyle = (MGGaugeStyle)[defaults integerForKey:kMGIconStyleKey];
    _interval = [defaults doubleForKey:kMGIntervalKey];
    if (_interval < 0.5) _interval = 1.0;
    _iconColorCustom = [defaults boolForKey:kMGIconColorCustomKey];
    _iconColor = MGColorFromStoreDict([defaults objectForKey:kMGIconColorValueKey]);
    if (_iconColorCustom && !_iconColor) _iconColorCustom = NO;
    _textColorCustom = [defaults boolForKey:kMGTextColorCustomKey];
    _textColor = MGColorFromStoreDict([defaults objectForKey:kMGTextColorValueKey]);
    if (_textColorCustom && !_textColor) _textColorCustom = NO;

    // 面板要显示哪几页：用户关掉过的都记在 kMGHiddenPagesKey 里
    _hiddenPages = [NSMutableSet set];
    for (NSNumber *n in [defaults arrayForKey:kMGHiddenPagesKey]) {
        if (n.integerValue >= 0 && n.integerValue < MGPageCount) [_hiddenPages addObject:@(n.integerValue)];
    }

    _powerHistory = [NSMutableArray array];
    _tempHistory = [NSMutableArray array];
    _fanHistory = [NSMutableArray array];
    _memoryHistory = [NSMutableArray array];
    _cpuUserHistory = [NSMutableArray array];
    _cpuSystemHistory = [NSMutableArray array];
    _netDownHistory = [NSMutableArray array];
    _netUpHistory = [NSMutableArray array];
    _diskReadHistory = [NSMutableArray array];
    _diskWriteHistory = [NSMutableArray array];
    _iconCache = [NSMutableDictionary dictionary];

    [self buildStatusItem];
    [self buildPopover];

    [self applyAppearanceAndStyle];
    [self setupFanControl];

    // 历史 / 降频 / 告警共用同一帧快照：先建好，首帧采样时一起喂。
    // 历史库第一次打开会建目录 + 建表，放在这里只做一次。
    _history = [MGHistory shared];
    [_history startWithInterval:_interval];
    _historyFetchedAt = 0;
    _throttle = [[MGThrottle alloc] init];

    __weak typeof(self) weakSelfInit = self;
    _alerts = [[MGAlerts alloc] init];
    _procWatch = [[MGProcWatch alloc] init];
    _toast = [[MGToast alloc] init];
    if (getenv("MG_LOW_BATTERY_DEMO")) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            MGBluetoothDevice *demo = [[MGBluetoothDevice alloc] init];
            demo.name = @"QingLong 4.0 Ultra 8K";
            demo.address = @"demo";
            demo.batteryCombined = 15;
            [self handleLowBatteryAlert:demo detail:@"电量仅剩 15%，请及时充电" pct:15];
        });
    }

    // 开发/预览钩子：--toast-demo 三秒后直接弹一次示例卡片，便于不制造真异常也能看位置与样式
    if (getenv("MG_TOAST_DEMO")) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            NSDictionary *demo = @{@"count": @1, @"name": @"DemoProc", @"score": @82,
                                   @"ratio": @6.8, @"mins": @4.0, @"watts": @3.4, @"bg": @YES,
                                   @"reason": @"不在前台、无可见窗口 · 已持续 4 分钟 · 同期整机升温 +9.2°C"};
            __weak typeof(self) weakSelf = self;
            [self showAnomalyToastWithSummary:demo
                                   anchorView:self->_statusItem.button
                                       onOpen:^{ [weakSelf openHistoryPage:nil]; }];
        });
    }
    _tempTrail = [NSMutableArray array];
    _alerts.onEvent = ^(MGAlertEvent *event) {
        __strong typeof(weakSelfInit) self = weakSelfInit;
        if (!self) return;
        if ([self isPanelShown] || self->_forcePanelSync) {
            self->_panelView.alertEvents = [self->_alerts recentEvents];
        }
        if ([self isPanelShown] && self->_panelView.page == MGPageHistory) {
            [self resizePanelToFit];
        }
    };

    _sampler = [[MGSampler alloc] init];
    _sampler.delegate = self;
    _sampler.interval = _interval;
    [_sampler start];
    // 蓝牙：首帧采样之后再刷一次，确保读取发生在 App 已完全启动、权限就绪之后
    MGBluetoothMonitor *btMon = [MGBluetoothMonitor shared];
    __weak typeof(self) weakSelfBT = self;
    btMon.onLowBatteryAlert = ^(MGBluetoothDevice *device, NSString *detail, int pct) {
        [weakSelfBT handleLowBatteryAlert:device detail:detail pct:pct];
    };
    btMon.onDevicesChanged = ^{
        [weakSelfBT bluetoothDevicesDidChange];
    };
    [btMon start];
    _panelView.needsDisplay = YES;

    // 首次先同步采一帧，避免菜单栏空白一拍；采样超时不会卡死启动
    _forcePanelSync = YES;
    MGSnapshot * _Nullable first = [self grabSample];
    if (first) [self samplerDidUpdate:first];
    _forcePanelSync = NO;
    [self startSamplerWatchdog];

    // v5 迁移：默认开启开机自启。延迟一点，避免和首帧采样抢主线程。
    if (enableAutostartOnLaunch) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [self setAutostartEnabled:YES];
        });
    }

    if (getenv("MG_DEBUG_PAGE")) {
        int pg = atoi(getenv("MG_DEBUG_PAGE"));
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            __strong typeof(weakSelfInit) self = weakSelfInit;
            if (!self) return;
            self->_panelView.page = (MGPage)pg;
            if (![self isPanelShown]) [self togglePopover];
            [self togglePopover];
            [self resizePanelToFit];
        });
    }

    // 调试用：带这个环境变量启动会自动弹出面板，方便截图核对真机渲染
    if (getenv("MG_DEBUG_POPOVER")) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [self togglePopover];
        });
    }
}

- (void)applicationWillTerminate:(NSNotification *)note {
    // 退出前把控制权交还系统；组件在连接断开时也会兜底把 F*Md 写回 0
    [[MGFanControl shared] handbackToSystemWithReason:@"退出 App"];
    [_samplerWatchdog invalidate];
    _samplerWatchdog = nil;
    [_sampler invalidate];
    [_history flush];   // 把最后一个不满 60 秒的窗口落盘，别丢掉退出前的数据
}

#pragma mark - 菜单栏

- (void)buildStatusItem {
    _statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    NSStatusBarButton *button = _statusItem.button;
    button.target = self;
    button.action = @selector(statusItemClicked:);
    [button sendActionOn:(NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp)];
    button.font = [NSFont monospacedDigitSystemFontOfSize:11.5 weight:NSFontWeightMedium];

    // 图标固定是内存压力胶囊，颜色随压力等级实时变化
    button.image = [self pressureImageWithFraction:0 level:1];
    button.imagePosition = NSImageLeading;
    button.imageScaling = NSImageScaleProportionallyDown;
}

/// 菜单栏图标的点尺寸；比系统默认的 18 略小，给它旁边的文字留空间
static const CGFloat kMGStatusIconSize = 16;

- (NSImage *)pressureImageWithFraction:(double)fraction level:(int)level {
    CGFloat scale = _statusItem.button.window.backingScaleFactor;
    if (scale <= 0) scale = NSScreen.mainScreen.backingScaleFactor;
    if (scale <= 0) scale = 2.0;
    NSString *appMatch = [NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:
                          @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
    BOOL dark = [appMatch isEqualToString:NSAppearanceNameDarkAqua];
    NSImage *img = MGPressureRingImage(fraction, level, kMGStatusIconSize, scale, dark);
    img.accessibilityDescription = [NSString stringWithFormat:@"内存压力 %@",
                                    level >= 4 ? @"危急" : (level >= 2 ? @"偏紧" : @"正常")];
    return img;
}

- (void)statusItemClicked:(id)sender {
    NSEvent *event = NSApp.currentEvent;
    if (event.type == NSEventTypeRightMouseUp ||
        (event.type == NSEventTypeLeftMouseUp && (event.modifierFlags & NSEventModifierFlagControl))) {
        [self showMenu];
        return;
    }
    if (_menuPanel.isVisible) [self closeMenuPanel];
    [self togglePopover];
}

#pragma mark - 面板

- (void)buildPopover {
    CGFloat w = [MGPanelView panelWidth];
    NSRect frame = NSMakeRect(0, 0, w, 480);

    // 玻璃风格靠 NSPopover 自带的毛玻璃材质，面板本身不再铺不透明底
    NSView *container = [[NSView alloc] initWithFrame:frame];
    container.wantsLayer = YES;

    // 中间夹一层滚动视图：面板高度收敛到屏幕可见区内，内容超高时内部滚动，不再硬裁底部卡片
    _scrollView = [[NSScrollView alloc] initWithFrame:frame];
    _scrollView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _scrollView.hasVerticalScroller = NO;
    _scrollView.hasHorizontalScroller = NO;
    _scrollView.drawsBackground = NO;
    _scrollView.contentView.drawsBackground = NO;
    _scrollView.contentView.backgroundColor = [NSColor clearColor];
    _scrollView.borderType = NSNoBorder;
    _scrollView.automaticallyAdjustsContentInsets = NO;
    _scrollView.contentView.contentInsets = NSEdgeInsetsZero;

    _panelView = [[MGPanelView alloc] initWithFrame:frame];
    _panelView.visiblePages = [self visiblePages];
    [self logVisiblePagesIfDebug];
    _panelView.autoresizingMask = NSViewWidthSizable;   // 宽度随滚动区，高度保持自然全高
    _scrollView.documentView = _panelView;
    [container addSubview:_scrollView];

    _popoverHost = container;
    NSViewController *vc = [[NSViewController alloc] init];
    vc.view = container;

    _popover = [[NSPopover alloc] init];
    _popover.contentViewController = vc;
    _popover.behavior = NSPopoverBehaviorTransient;
    _popover.animates = NO;
    _popover.contentSize = NSMakeSize([MGPanelView panelWidth], 480);

    // 面板关闭后停掉 60fps 动画循环，别让它在后台空转
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(popoverDidClose:)
                                                 name:NSPopoverDidCloseNotification
                                               object:_popover];

    // 切页后高度会变，交给宿主重设 popover 尺寸
    __weak typeof(self) weakSelf = self;
    _panelView.onLayoutChanged = ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        if (self->_panelView.page == MGPageHistory) [self prefetchHistoryIfNeeded];
        [self resizePanelToFit];
    };

    // 「历史」页切范围：立即按新范围重查，不用等下一次定时刷新
    _panelView.onHistoryRangeChanged = ^(MGHistoryRange range) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_historyFetching = NO;
        self->_historyFetchedAt = 0;
        [self prefetchHistoryIfNeeded];
    };

    // 「历史」页「对比上周」：打开就把上周曲线补上，没预取过则立刻重查
    _panelView.onHistoryCompareChanged = ^(BOOL on) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        if (on && self->_history.previousSeriesCacheEmpty) {
            self->_historyFetchedAt = 0;
            [self prefetchHistoryIfNeeded];
            return;
        }
        [self applyHistorySeriesForRange:self->_panelView.historyRange];
    };

    // 「历史」页页脚：清空库。先问一句，避免误点把 7 天数据一次性扔了。
    _panelView.onClearHistory = ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        NSAlert *ask = [[NSAlert alloc] init];
        ask.messageText = @"清空历史库？";
        ask.informativeText = @"会删除本机保存的全部采样与每日电量记录，操作不可撤销。"
                              @"曲线会立刻变成空的，之后按当前间隔重新积累。";
        [ask addButtonWithTitle:@"清空"];
        [ask addButtonWithTitle:@"取消"];
        ask.alertStyle = NSAlertStyleWarning;
        if ([ask runModal] != NSAlertFirstButtonReturn) return;

        [self->_history clearAll];
        self->_historyFetching = NO;
        self->_historyFetchedAt = 0;
        self->_dailyBoardFetchedAt = 0;
        self->_panelView.historyDailyBoard = @{};
        [self applyHistorySeriesForRange:self->_panelView.historyRange];
        [self resizePanelToFit];
    };
}

#pragma mark - 风扇调速（执行层）

- (void)syncFanPanel {
    MGFanControl *fc = [MGFanControl shared];
    _panelView.fanMode = (NSInteger)fc.mode;
    _panelView.fanManualPercent = fc.manualPercent;
    _panelView.fanExecutorAvailable = fc.executorAvailable;
    _panelView.fanControlNote = fc.lastExecutorError ?: @"";
    [_panelView setNeedsDisplay:YES];
}

- (void)setupFanControl {
    MGFanControl *fc = [MGFanControl shared];
    __weak typeof(self) weakSelf = self;

    fc.onStateChanged = ^{
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;
        [self2 syncFanPanel];
        if ([self2 isPanelShown]) [self2 resizePanelToFit];
    };

    _panelView.onFanModeChanged = ^(NSInteger mode) {
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;
        MGFanControl *c = [MGFanControl shared];
        if ((MGFanMode)mode == MGFanModeAuto) {
            [c handbackToSystemWithReason:@"切回系统自动"];
        } else {
            c.mode = (MGFanMode)mode;
            if (self2->_lastSnapshot) [c applySnapshot:self2->_lastSnapshot];
            [c noteModeEvent:(MGFanMode)mode];
        }
        [self2 syncFanPanel];
        if ([self2 isPanelShown]) [self2 resizePanelToFit];
    };

    _panelView.onFanManualPercentChanged = ^(double percent) {
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;
        MGFanControl *c = [MGFanControl shared];
        c.manualPercent = percent;
        if (self2->_lastSnapshot) [c applySnapshot:self2->_lastSnapshot];
    };

    _panelView.onFanCurveChanged = ^{
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;
        MGFanControl *c = [MGFanControl shared];
        if (self2->_lastSnapshot) [c applySnapshot:self2->_lastSnapshot];
        [self2 syncFanPanel];
    };

    _panelView.onFanHandback = ^{
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;
        [[MGFanControl shared] handbackToSystemWithReason:@"用户点恢复系统控制"];
        [self2 syncFanPanel];
        if ([self2 isPanelShown]) [self2 resizePanelToFit];
    };

    _panelView.onFanInstallHelper = ^{
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;
        if (self2->_panelView.fanInstalling) return;
        self2->_panelView.fanInstalling = YES;
        self2->_panelView.fanControlNote = @"正在等待管理员授权…";
        [self2->_panelView setNeedsDisplay:YES];
        [[MGFanControl shared] installHelperWithCompletion:^(BOOL ok, NSString *message) {
            __strong typeof(weakSelf) self3 = weakSelf;
            if (!self3) return;
            self3->_panelView.fanInstalling = NO;
            self3->_panelView.fanControlNote = message ?: @"";
            [self3 syncFanPanel];
            if ([self3 isPanelShown]) [self3 resizePanelToFit];
        }];
    };

    [self syncFanPanel];
    [fc refreshExecutorAvailabilityWithCompletion:^(BOOL available) {
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;
        [self2 syncFanPanel];
    }];
}

#pragma mark - 更新检查

/// 蓝牙设备列表或电量变化：直接把最新蓝牙字段写进当前快照并重绘，不等下一秒采样
- (void)bluetoothDevicesDidChange {
    MGBluetoothMonitor *bt = [MGBluetoothMonitor shared];
    if (_lastSnapshot) {
        _lastSnapshot.bluetoothState = bt.state;
        _lastSnapshot.bluetoothDevices = bt.devices;
        _lastSnapshot.bluetoothPairedCount = bt.pairedCount;
    }
    _panelView.snapshot = _lastSnapshot;
    _panelView.needsDisplay = YES;
}

- (void)setupUpdateChecker {
    MGUpdate *upd = [MGUpdate shared];

    // 启动后安静查一次：24 小时内查过就用缓存，不发请求（结果展示在右键菜单的「检查更新」行）
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [upd checkIfDue];

        // 开发验证钩子：查到新版本就自己走完整更新流程（正常使用必须点按钮确认）
        if (!getenv("MG_UPDATE_AUTOSTART")) return;
        __block NSInteger tries = 0;
        [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *tm) {
            tries++;
            if (upd.status == MGUpdateStatusAvailable) {
                [tm invalidate];
                [upd startUpdate];
            } else if (tries > 40) {
                [tm invalidate];
            }
        }];
    });
}

/// 有新版本时的唯一确认：确认后自动下载、替换、重启，不开任何网页
- (void)confirmAndUpdate:(MGUpdate *)u {
    [NSApp activateIgnoringOtherApps:YES];
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:@"更新到 %@？", u.latestVersion ?: @"新版本"];
    alert.informativeText = [NSString stringWithFormat:
        @"当前 v%@。点「下载并更新」会自动下载更新包、替换 App 并重新打开，不需要你去网页下载。",
        u.currentVersion];
    [alert addButtonWithTitle:@"下载并更新"];
    [alert addButtonWithTitle:@"取消"];
    alert.alertStyle = NSAlertStyleInformational;
    if ([alert runModal] == NSAlertFirstButtonReturn) [u startUpdate];
}

- (BOOL)isPanelShown {
    return _popover.isShown || (_clearPanel && _clearPanel.isVisible);
}

- (NSWindow *)mainPanelWindow {
    if (MGStyleIsTransparent(_style) && _clearPanel && _clearPanel.isVisible) return _clearPanel;
    return _popover.contentViewController.view.window ?: _clearPanel;
}

/// 轻墨 / 卡片 / 轻雾样式的宿主：无边框透明 NSPanel（NSPopover 自带系统材质，无法自定义透明度）
- (void)ensureClearPanel {
    if (_clearPanel) return;
    NSPanel *p = [[MGMenuPanel alloc] initWithContentRect:NSMakeRect(0, 0, [MGPanelView panelWidth], 480)
                                                 styleMask:NSWindowStyleMaskBorderless
                                                   backing:NSBackingStoreBuffered
                                                     defer:NO];
    p.opaque = NO;
    p.backgroundColor = [NSColor clearColor];
    p.hasShadow = NO;
    p.level = NSPopUpMenuWindowLevel;
    p.hidesOnDeactivate = NO;
    p.movableByWindowBackground = NO;
    p.releasedWhenClosed = NO;
    p.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                           NSWindowCollectionBehaviorFullScreenAuxiliary |
                           NSWindowCollectionBehaviorStationary;
    // 透明描边直接压在壁纸上，固定按深色外观解析文字色，避免浅色系统下主文字变黑
    p.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    NSView *host = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, [MGPanelView panelWidth], 480)];
    host.wantsLayer = YES;
    host.layer.backgroundColor = [NSColor clearColor].CGColor;
    p.contentView = host;

    // 轻雾玻璃：放在滚动视图下层的系统背景模糊（默认隐藏，仅 C 方案显示）
    NSVisualEffectView *blur = [[NSVisualEffectView alloc] initWithFrame:host.bounds];
    blur.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    blur.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    blur.material = NSVisualEffectMaterialHUDWindow;
    blur.state = NSVisualEffectStateActive;
    blur.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    blur.hidden = YES;
    [host addSubview:blur];
    _clearBlurView = blur;
    _clearPanel = p;
}

- (void)removeClearPanelMonitors {
    if (_panelGlobalMonitor) {
        [NSEvent removeMonitor:_panelGlobalMonitor];
        _panelGlobalMonitor = nil;
    }
    if (_panelLocalMonitor) {
        [NSEvent removeMonitor:_panelLocalMonitor];
        _panelLocalMonitor = nil;
    }
}

- (void)installClearPanelMonitors {
    if (_panelGlobalMonitor) return;
    __weak typeof(self) weakSelf = self;
    _panelGlobalMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:
        (NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown)
        handler:^(NSEvent *event) {
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            if (s->_clearPanel.isVisible) [s hideMainPanel];
        }];
    _panelLocalMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:
        (NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown | NSEventMaskKeyDown)
        handler:^NSEvent *(NSEvent *event) {
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return event;
            if (!s->_clearPanel.isVisible) return event;
            if (event.type == NSEventTypeKeyDown) {
                if (event.keyCode == 53) {          // Esc
                    [s hideMainPanel];
                    return nil;
                }
                return event;
            }
            NSPoint p = [NSEvent mouseLocation];
            if (NSPointInRect(p, s->_clearPanel.frame)) return event;
            NSWindow *w = s->_statusItem.button.window;
            if (w && NSPointInRect(p, w.frame)) return event;   // 点状态栏图标交给按钮自己切换
            [s hideMainPanel];
            return event;
        }];
}

- (void)hostScrollViewIn:(NSView *)host {
    if (!host || _scrollView.superview == host) return;
    [_scrollView removeFromSuperview];
    _scrollView.frame = host.bounds;
    _scrollView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [host addSubview:_scrollView];
}

- (void)layoutClearPanelWithSize:(NSSize)size {
    [self ensureClearPanel];
    NSStatusBarButton *button = _statusItem.button;
    NSWindow *btnWin = button.window;
    NSScreen *screen = btnWin.screen ?: [NSScreen mainScreen];
    NSRect vis = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1440, 900);
    NSRect btn = btnWin ? btnWin.frame : NSMakeRect(NSMaxX(vis) - 40, 0, 24, 24);
    CGFloat x = NSMidX(btn) - size.width / 2.0;
    x = MAX(NSMinX(vis) + 8, MIN(x, NSMaxX(vis) - size.width - 8));
    CGFloat yTop = NSMinY(btn) - 5.0;
    CGFloat y = MAX(NSMinY(vis) + 8, yTop - size.height);
    [_clearPanel setFrame:NSMakeRect(round(x), round(y), size.width, size.height) display:YES];
    _clearPanel.contentView.frame = NSMakeRect(0, 0, size.width, size.height);
    _clearBlurView.frame = _clearPanel.contentView.bounds;
    _scrollView.frame = _clearPanel.contentView.bounds;
}

- (void)hideMainPanel {
    if (_popover.isShown) [_popover performClose:nil];
    if (_clearPanel.isVisible) {
        [_clearPanel orderOut:nil];
        [self removeClearPanelMonitors];
        [_panelView setAnimating:NO];
    }
}

- (void)togglePopover {
    [_toast dismiss];
    if ([self isPanelShown]) {
        [self hideMainPanel];
        return;
    }
    // 打开瞬间先用缓存刷新一次，并把尺寸算准，否则首帧会被旧的 contentSize 裁掉底部
    _historyFetchedAt = 0;
    // 打开面板时强制重读一次已连接 BLE 外设电量（忽略 30 秒冷却），回来后再即时刷新 UI
    [[MGBluetoothMonitor shared] refreshNowForceBattery];
    MGSnapshot * _Nullable openSnap = [self grabSample];
    if (openSnap) {
        _forcePanelSync = YES;
        [self samplerDidUpdate:openSnap];
        _forcePanelSync = NO;
        [self resizePanelToFit];
    }

    NSStatusBarButton *button = _statusItem.button;

    if (getenv("MG_DEBUG_POPOVER")) {
        // 调试：无人点击时也要能稳定弹出，否则 transient 会立刻关掉
        _popover.behavior = NSPopoverBehaviorApplicationDefined;
        [NSApp activateIgnoringOtherApps:YES];
        fprintf(stderr, "[debug] button frame=%.0f,%.0f %.0fx%.0f window=%s title=%s\n",
                button.frame.origin.x, button.frame.origin.y,
                button.frame.size.width, button.frame.size.height,
                button.window ? "有" : "无", button.title.UTF8String);
    }

    if (MGStyleIsTransparent(_style)) {
        [self ensureClearPanel];
        [self hostScrollViewIn:_clearPanel.contentView];
        [self resizePanelToFit];
        [NSApp activateIgnoringOtherApps:YES];
        [_clearPanel makeKeyAndOrderFront:nil];
        [self installClearPanelMonitors];
    } else {
        [_popover showRelativeToRect:button.bounds ofView:button preferredEdge:NSRectEdgeMinY];
    }
    [_panelView setAnimating:YES];   // 淡入 + 环形扫入

    if (getenv("MG_DEBUG_POPOVER")) {
        fprintf(stderr, "[debug] panel shown=%s at %s\n",
                [self isPanelShown] ? "是" : "否",
                NSStringFromRect([self mainPanelWindow].frame).UTF8String);
    }
}

- (void)applyAppearanceAndStyle {
    switch (_appearance) {
        case MGAppearanceLight:
            _popover.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
            break;
        case MGAppearanceDark:
            _popover.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
            break;
        default:
            _popover.appearance = nil;   // 跟随系统
            break;
    }
    MGSurfaceMode surface = MGSurfaceNormal;
    if (_style == MGStyleInk) surface = MGSurfaceInk;
    else if (_style == MGStyleCard) surface = MGSurfaceCard;
    else if (_style == MGStyleMist) surface = MGSurfaceMist;
    MGSetSurfaceMode(surface);
    _panelView.glassEnabled = (_style == MGStyleGlass);
    _panelView.customPanelFill = nil;
    _panelView.customBorderAlpha = 0;
    _panelView.customHeaderWashAlpha = 0;
    if (_style == MGStyleInk) {
        // 真机窗口里常有高对比白字，50% 仍会透字；58% 既能保留壁纸轮廓又能稳住白字对比
        _panelView.customPanelFill = [NSColor colorWithSRGBRed:6.0/255.0 green:8.0/255.0 blue:11.0/255.0 alpha:0.58];
        _panelView.customBorderAlpha = 0.30;
    } else if (_style == MGStyleCard) {
        // 面板本身保持全透明，托底交给每张卡片（MGCardFill 58% 深底）与顶部表头暗带
        _panelView.customBorderAlpha = 0.26;
        _panelView.customHeaderWashAlpha = 0.58;
    } else if (_style == MGStyleMist) {
        // 深墨叠加在系统模糊层之上，避免模糊层过暗；具体透明度在真机截图里再校
        _panelView.customPanelFill = [NSColor colorWithSRGBRed:6.0/255.0 green:8.0/255.0 blue:11.0/255.0 alpha:0.10];
        _panelView.customBorderAlpha = 0.28;
    }

    if (MGStyleIsTransparent(_style)) {
        [self ensureClearPanel];
        if ([self isPanelShown]) [self hideMainPanel];
        _clearBlurView.hidden = (_style != MGStyleMist);
        [self hostScrollViewIn:_clearPanel.contentView];
        _clearPanel.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    } else {
        if (_clearPanel.isVisible) [self hideMainPanel];
        _clearBlurView.hidden = YES;
        if (_popoverHost) [self hostScrollViewIn:_popoverHost];
    }
    [self resizePanelToFit];
    [_panelView setNeedsDisplay:YES];
}

- (void)changeAppearance:(NSMenuItem *)sender {
    _appearance = (MGAppearance)sender.tag;
    [[NSUserDefaults standardUserDefaults] setInteger:_appearance forKey:kMGAppearanceKey];
    [self applyAppearanceAndStyle];
}

- (void)changeStyle:(NSMenuItem *)sender {
    _style = (MGStyle)sender.tag;
    [[NSUserDefaults standardUserDefaults] setInteger:_style forKey:kMGStyleKey];
    [self applyAppearanceAndStyle];
}

- (void)popoverDidClose:(NSNotification *)note {
    [_panelView setAnimating:NO];
}

- (void)resizePanelToFit {
    // 屏幕可见区（已扣菜单栏和 Dock）再留 24pt 余量，保证 popover 顶部页签不被挤出去
    NSScreen *screen = _statusItem.button.window.screen ?: [NSScreen mainScreen];
    CGFloat maxH = screen.visibleFrame.size.height - 24.0;
    _panelView.maxHeight = maxH > 200 ? maxH : 0;

    // natural 是内容自然全高（行数已按上限做过收敛）；可视高度收敛到屏幕内，
    // 超出的部分留在 documentView 里由滚动视图承载，不再硬裁底部卡片。
    NSSize natural = [_panelView fittingSizeForSnapshot:_lastSnapshot];
    CGFloat visibleH = MIN(natural.height, _panelView.maxHeight > 0 ? _panelView.maxHeight : CGFLOAT_MAX);
    NSSize size = NSMakeSize(natural.width, visibleH);

    if (MGStyleIsTransparent(_style)) {
        [self layoutClearPanelWithSize:size];
    } else {
        NSView *container = _scrollView.superview ?: _popoverHost;
        if (container) {
            NSRect cf = container.frame;
            cf.size = size;
            container.frame = cf;
        }
        if (container) _scrollView.frame = container.bounds;
        if (fabs(_popover.contentSize.height - size.height) > 0.5) {
            _popover.contentSize = size;
        }
    }

    _panelView.frame = NSMakeRect(0, 0, natural.width, natural.height);
}

#pragma mark - 采样回调

/// 角点优先级：降频红点 > 后台异常黄点
- (int)statusBadge {
    // 反向供电优先级最高：红色警示，点告警条直接跳「电路」页
    if (_lastSnapshot.powerSource.reversePowerActive) return 1;
    if (_lastThrottle.throttled) return 1;
    MGProcAnomaly *a = _procWatch.top;
    if (a && a.score >= 50) return 2;
    return 0;
}

/// 菜单栏红/黄点的一句话解释：菜单悬停提示与面板顶部告警条共用，两边说法必须一致
- (NSString *)badgeExplanationForBadge:(int)badge {
    if (badge == 1) {
        MGPowerSourceInfo *ps = _lastSnapshot.powerSource;
        if (ps.reversePowerActive) {
            NSMutableArray<NSString *> *names = [NSMutableArray array];
            for (MGPowerPortInfo *p in ps.reversePorts) [names addObject:p.name];
            return [NSString stringWithFormat:@"反向供电 · %@ 对外供电 · 已记录",
                    [names componentsJoinedByString:@"、"]];
        }
        MGThrottleState *th = _lastThrottle;
        NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObject:@"正在降频"];
        if (th && th.reason.length) [parts addObject:th.reason];
        return [parts componentsJoinedByString:@" · "];
    }
    if (badge == 2) {
        NSDictionary *pw = _procWatch.summary;
        if ([pw[@"count"] integerValue] != 1) return @"后台异常";
        NSString *nm = pw[@"name"] ?: @"某个进程";
        double mins = [pw[@"mins"] doubleValue];
        double watts = [pw[@"watts"] doubleValue];
        return [NSString stringWithFormat:@"后台异常 · %@ · 持续 %.0f 分钟 · %.1f W",
                nm, MAX(0.0, mins), watts];
    }
    return nil;
}

- (void)samplerDidUpdate:(MGSnapshot *)snapshot {
    _samplerLastReplyAt = [NSDate timeIntervalSinceReferenceDate];
    _lastSnapshot = snapshot;

    // 三条新链路都只吃这一帧，顺序无所谓但必须每帧都喂
    [_history recordSnapshot:snapshot];
    [_throttle observeSnapshot:snapshot];
    _lastThrottle = [_throttle state];
    [_alerts evaluateSnapshot:snapshot];
    [self evaluateReversePowerWithSnapshot:snapshot];

    // 风扇调速：按当前模式把目标转速写进 SMC（只在已装组件且非系统自动时生效）
    [[MGFanControl shared] applySnapshot:snapshot];
    [self syncFanPanel];

    // 后台异常程序检测：能耗榜 + 「近 5 分钟整机温度变化」一起喂进去打分
    {
        double cpuT = fmax(snapshot.temps.cpuP, snapshot.temps.cpuE);
        if (!isnan(cpuT)) {
            [_tempTrail addObject:@[@(snapshot.timestamp), @(cpuT)]];
            while (_tempTrail.count > 400) [_tempTrail removeObjectAtIndex:0];
        }
        double slope = NAN;
        if (_tempTrail.count > 2) {
            NSArray *last = _tempTrail.lastObject;
            for (NSArray *kv in _tempTrail) {
                if ([last[0] doubleValue] - [kv[0] doubleValue] <= 300.0) {
                    slope = [last[1] doubleValue] - [kv[1] doubleValue];
                    break;
                }
            }
        }
        [_procWatch ingest:snapshot.topEnergyProcesses
                    atTime:snapshot.timestamp
                 tempSlope:slope];

        if ([_procWatch shouldNotifyTop]) {
            MGProcAnomaly *a = _procWatch.top;
            [_alerts emitExternalRule:MGAlertRuleRunaway
                               detail:[NSString stringWithFormat:@"%@ · %@",
                                       a.name, a.reason]];
            if (![self isPanelShown]) {
                __weak typeof(self) weakSelf = self;
                [self showAnomalyToastWithSummary:_procWatch.summary
                                       anchorView:_statusItem.button
                                           onOpen:^{
                    [weakSelf openHistoryPage:nil];
                }];
            }
        }
    }

    // 趋势数据：缺值不补点，避免曲线被拉平
    if (!isnan(snapshot.power.wallW)) {
        [_powerHistory addObject:@(snapshot.power.wallW)];
    }
    double cpuT = fmax(snapshot.temps.cpuP, snapshot.temps.cpuE);
    if (!isnan(cpuT)) {
        [_tempHistory addObject:@(cpuT)];
    }
    if (snapshot.memory.total) {
        [_memoryHistory addObject:@((double)snapshot.memory.used / (double)snapshot.memory.total)];
    }
    if (snapshot.fans.count > 0 && !isnan(snapshot.fans.fan[0].actualRPM)) {
        [_fanHistory addObject:@(snapshot.fans.fan[0].actualRPM)];
    }
    if (!isnan(snapshot.cpu.user)) [_cpuUserHistory addObject:@(snapshot.cpu.user)];
    if (!isnan(snapshot.cpu.system)) [_cpuSystemHistory addObject:@(snapshot.cpu.system)];
    [_netDownHistory addObject:@(snapshot.net.downBps)];
    [_netUpHistory addObject:@(snapshot.net.upBps)];
    [_diskReadHistory addObject:@(snapshot.disk.readBps)];
    [_diskWriteHistory addObject:@(snapshot.disk.writeBps)];
    NSUInteger histCap = MGHistoryCapacity(_interval);
    while (_powerHistory.count > histCap)  [_powerHistory removeObjectAtIndex:0];
    while (_tempHistory.count > histCap)   [_tempHistory removeObjectAtIndex:0];
    while (_fanHistory.count > histCap)    [_fanHistory removeObjectAtIndex:0];
    while (_memoryHistory.count > histCap) [_memoryHistory removeObjectAtIndex:0];
    while (_cpuUserHistory.count > histCap)   [_cpuUserHistory removeObjectAtIndex:0];
    while (_cpuSystemHistory.count > histCap) [_cpuSystemHistory removeObjectAtIndex:0];
    while (_netDownHistory.count > histCap)  [_netDownHistory removeObjectAtIndex:0];
    while (_netUpHistory.count > histCap)    [_netUpHistory removeObjectAtIndex:0];
    while (_diskReadHistory.count > histCap) [_diskReadHistory removeObjectAtIndex:0];
    while (_diskWriteHistory.count > histCap)[_diskWriteHistory removeObjectAtIndex:0];

    [[MGFanProbe shared] appendSnapshot:snapshot];

    [self attachProcessIcons:snapshot];

    [self autoHidePagesForThisMachine:snapshot];

    [self updateStatusTitle:snapshot];

    // 面板收起时只维护后台数据，不把十几项属性逐帧写进视图、也不触发重绘；
    // 打开面板时会用 _forcePanelSync 强制同步一次最新快照。
    if ([self isPanelShown] || _forcePanelSync) {
        _panelView.snapshot = snapshot;
        _panelView.procWatchSummary = _procWatch.summary;
        {
            int b = [self statusBadge];
            _panelView.alertBadge = b;
            _panelView.alertText = [self badgeExplanationForBadge:b] ?: @"";
            _panelView.alertTargetPage = (b == 1 && snapshot.powerSource.reversePowerActive)
                ? MGPageCircuit : -1;
        }
        _panelView.powerHistory = _powerHistory;
        _panelView.tempHistory = _tempHistory;
        _panelView.fanHistory = _fanHistory;
        _panelView.memoryHistory = _memoryHistory;
        _panelView.cpuUserHistory = _cpuUserHistory;
        _panelView.cpuSystemHistory = _cpuSystemHistory;
        _panelView.netDownHistory = _netDownHistory;
        _panelView.netUpHistory = _netUpHistory;
        _panelView.diskReadHistory = _diskReadHistory;
        _panelView.diskWriteHistory = _diskWriteHistory;
        _panelView.refreshText = [NSString stringWithFormat:@"%.1fs", _interval];
        _panelView.refreshInterval = _interval;
        _panelView.throttleState = _lastThrottle;
        _panelView.historyThrottleDays = [_throttle dailySecondsMap];
        _panelView.alertEvents = [_alerts recentEvents];
        _panelView.historyAlertDays = [_alerts dailyCountMap];
    }

    if ([self isPanelShown]) {
        if (_panelView.page == MGPageHistory) [self prefetchHistoryIfNeeded];
        [self resizePanelToFit];
    }
}

#pragma mark - 采样看门狗

- (MGSnapshot * _Nullable)grabSample {
    static const NSTimeInterval kMGUISampleTimeout = 1.5;
    MGSnapshot *snap = [_sampler sampleOnceWithTimeout:kMGUISampleTimeout];
    if (snap) return snap;
    NSLog(@"[sampler] 打开/启动时采样超过 %.1fs 未返回，重建采样器", kMGUISampleTimeout);
    [self rebuildSampler];
    return [_sampler sampleOnceWithTimeout:kMGUISampleTimeout];
}

- (void)rebuildSampler {
    MGSampler *old = _sampler;
    if (old) {
        old.delegate = nil;
        [old invalidate];
    }
    MGSampler *fresh = [[MGSampler alloc] init];
    fresh.delegate = self;
    fresh.interval = _interval;
    _sampler = fresh;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    _samplerStartedAt = now;
    _samplerLastReplyAt = now;
    [fresh start];
}

- (void)startSamplerWatchdog {
    [_samplerWatchdog invalidate];
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    _samplerStartedAt = now;
    _samplerLastReplyAt = now;
    __weak typeof(self) weakSelf = self;
    _samplerWatchdog = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t) {
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) { [t invalidate]; return; }
        [self samplerWatchdogTick];
    }];
    _samplerWatchdog.tolerance = 0.2;
    [NSRunLoop.mainRunLoop addTimer:_samplerWatchdog forMode:NSRunLoopCommonModes];
}

- (void)samplerWatchdogTick {
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    NSTimeInterval limit = MAX(3.0, _interval * 3.0);
    // 启动/重建宽限期：至少等 10 秒，给首帧足够时间
    if (now - _samplerStartedAt < MAX(10.0, limit)) return;
    if (now - _samplerLastReplyAt <= limit) return;
    NSLog(@"[sampler] 看门狗：%.1f 秒无新样本（阈值 %.1f 秒），重建采样器",
          now - _samplerLastReplyAt, limit);
    [self rebuildSampler];
}

#pragma mark - 历史页数据

/// 历史查询是异步的：面板只读缓存，这里负责「缓存该有什么」。
/// 15 秒节流，避免 0.5 秒一帧把 SQLite 打满。
- (void)prefetchHistoryIfNeeded {
    if (!_history || _historyFetching) return;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (_historyFetchedAt > 0 && now - _historyFetchedAt < 15.0) {
        [self applyHistorySeriesForRange:_panelView.historyRange];
        return;
    }
    _historyFetchedAt = now;
    _historyFetching = YES;

    MGHistoryRange range = _panelView.historyRange;
    __weak typeof(self) weakSelf = self;

    // 长期档案（7 天温度 / 30 天电池）跟历史查询一起刷，但它一天才变一次，5 分钟足够
    if (now - _dailyBoardFetchedAt > 300.0) {
        _dailyBoardFetchedAt = now;
        [_history prefetchDailyBoardWithCompletion:^{
            __strong typeof(weakSelf) self = weakSelf;
            if (!self) return;
            self->_panelView.historyDailyBoard = [self->_history cachedDailyBoard];
        }];
    }

    [_history prefetchRange:range completion:^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        self->_historyFetching = NO;
        [self applyHistorySeriesForRange:self->_panelView.historyRange];
    }];
}

- (void)applyHistorySeriesForRange:(MGHistoryRange)range {
    NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *series = [NSMutableDictionary dictionary];
    for (int i = 0; i < MGMetricCount; i++) {
        NSArray<NSNumber *> *values = [_history cachedSeriesForMetric:(MGMetric)i range:range];
        if (values.count) series[@(i)] = values;
    }
    _panelView.historySeries = series;
    _panelView.historyTimestamps = [_history cachedTimestampsForRange:range] ?: @[];

    // 7 天档 + 对比开关：把上周同期一起回灌（只在面板真要画时才拷）
    NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *prev = nil;
    if (range == MGHistoryRange7D && _panelView.historyCompareEnabled) {
        prev = [NSMutableDictionary dictionary];
        for (int i = 0; i < MGMetricCount; i++) {
            NSArray<NSNumber *> *values = [_history cachedPreviousSeriesForMetric:(MGMetric)i range:range];
            if (values.count) prev[@(i)] = values;
        }
    }
    _panelView.historyPreviousSeries = prev ?: @{};
    _panelView.historyTodaySummary = [_history cachedTodaySummary] ?: @{};
    _panelView.procWatchSummary = _procWatch.summary;
    _panelView.historyStorageText = [_history storageSummaryText];
}

/// 进程图标只能在主线程碰 AppKit，采样线程只给出 pid
- (void)attachProcessIcons:(MGSnapshot *)snapshot {
    MGPage page = _panelView.page;
    if (!([self isPanelShown] || _forcePanelSync) ||
        (page != MGPageMemory && page != MGPageOverview)) return; // 面板隐藏或不在进程页就别花开销
    NSArray<MGProcessInfo *> *targets = (page == MGPageOverview)
        ? snapshot.topCPUProcesses : snapshot.topProcesses;
    for (MGProcessInfo *p in targets) {
        if (p.icon) continue;
        NSNumber *key = @(p.pid);
        NSImage *cached = _iconCache[key];
        if (cached) { p.icon = cached; continue; }
        NSRunningApplication *app =
            [NSRunningApplication runningApplicationWithProcessIdentifier:p.pid];
        NSImage *icon = app.icon;
        if (icon) {
            _iconCache[key] = icon;
            p.icon = icon;
        }
    }
}

- (void)updateStatusTitle:(MGSnapshot *)s {
    // 图标固定是内存压力胶囊：液柱高度跟「当前显示的内存指标」，颜色跟压力等级。
    // 副读数可选在环右侧并排一个彩色温度计（CPU 或电池），颜色随温度分档。
    double usedFrac = s.memory.total ? (double)s.memory.used / (double)s.memory.total : 0;
    double pressurePct = isnan(s.memory.pressurePct) ? 0 : s.memory.pressurePct;
    // 风扇模式：液柱 = 当前转速在量程里的位置，颜色跟 CPU 温度走（转得快本身不算坏事，热才算）
    double fanFrac = 0;
    if (s.fans.count > 0) {
        double r = s.fans.fan[0].actualRPM, lo = s.fans.fan[0].minRPM, hi = s.fans.fan[0].maxRPM;
        if (!isnan(r) && !isnan(lo) && !isnan(hi) && hi > lo) {
            fanFrac = MAX(0.0, MIN(1.0, (r - lo) / (hi - lo)));
        }
    }
    double ringFrac = (_mode == MGStatusModeMemoryPressure) ? pressurePct
                    : (_mode == MGStatusModeFanRPM) ? fanFrac : usedFrac;
    int level = s.memory.pressure > 0 ? s.memory.pressure : 1;
    if (_mode == MGStatusModeFanRPM) {
        MGTempStat fp = s.tempStats.group[0], fe = s.tempStats.group[1];
        double ft = fp.count ? fp.avg : s.temps.cpuP;
        if (fe.count && (isnan(ft) || fe.avg > ft)) ft = fe.avg;
        level = isnan(ft) ? 1 : (ft >= 80 ? 4 : (ft >= 62 ? 2 : 1));
    }

    // ---- 可多选副读数：按位掩码收集要显示的项（固定按枚举顺序） ----
    NSMutableArray<NSDictionary *> *extras = [NSMutableArray array];

    for (int e = (int)MGStatusExtraCPUTemp; e <= (int)MGStatusExtraNet; e++) {
        if (!(_extraMask & (1 << (e - 1)))) continue;
        MGStatusExtra ex = (MGStatusExtra)e;
        if (!MGStatusExtraAvailable(ex, s)) continue;   // 本机无对应数据时静默略过

        switch (ex) {
            case MGStatusExtraCPUTemp: {
                MGTempStat p = s.tempStats.group[0], e2 = s.tempStats.group[1];
                double t = p.count ? p.avg : s.temps.cpuP;
                if (e2.count && (isnan(t) || e2.avg > t)) t = e2.avg;
                NSString *txt = isnan(t) ? @"—°C" : [NSString stringWithFormat:@"%.1f°C", t];
                [extras addObject:@{ @"kind": @1, @"text": txt, @"temp": @(t), @"battery": @NO,
                                     @"slot": @"188.8°C", @"name": @"CPU 温度", @"value": txt }];
                break;
            }
            case MGStatusExtraBatteryTemp: {
                double t = s.battery.temperatureC;
                if (isnan(t)) t = s.temps.battery;
                if (isnan(t) && s.tempStats.group[3].count) t = s.tempStats.group[3].avg;
                NSString *txt = isnan(t) ? @"—°C" : [NSString stringWithFormat:@"%.1f°C", t];
                [extras addObject:@{ @"kind": @1, @"text": txt, @"temp": @(t), @"battery": @YES,
                                     @"slot": @"188.8°C", @"name": @"电池温度", @"value": txt }];
                break;
            }
            case MGStatusExtraGPUTemp: {
                double t = s.tempStats.group[2].count ? s.tempStats.group[2].avg : s.temps.gpu;
                NSString *txt = isnan(t) ? @"—°C" : [NSString stringWithFormat:@"%.1f°C", t];
                [extras addObject:@{ @"kind": @1, @"text": txt, @"temp": @(t), @"battery": @NO,
                                     @"slot": @"188.8°C", @"name": @"GPU 温度", @"value": txt }];
                break;
            }
            case MGStatusExtraMemoryTemp: {
                double t = s.tempStats.group[5].count ? s.tempStats.group[5].avg : s.temps.memoryIO;
                NSString *txt = isnan(t) ? @"—°C" : [NSString stringWithFormat:@"%.1f°C", t];
                [extras addObject:@{ @"kind": @1, @"text": txt, @"temp": @(t), @"battery": @NO,
                                     @"slot": @"188.8°C", @"name": @"内存温度", @"value": txt }];
                break;
            }
            case MGStatusExtraSSDTemp: {
                double t = s.tempStats.group[4].count ? s.tempStats.group[4].avg : s.temps.ssd;
                NSString *txt = isnan(t) ? @"—°C" : [NSString stringWithFormat:@"%.1f°C", t];
                [extras addObject:@{ @"kind": @1, @"text": txt, @"temp": @(t), @"battery": @NO,
                                     @"slot": @"188.8°C", @"name": @"SSD 温度", @"value": txt }];
                break;
            }
            case MGStatusExtraPower: {
                NSString *txt = isnan(s.power.wallW) ? @"—W"
                              : [NSString stringWithFormat:@"%.1fW", s.power.wallW];
                [extras addObject:@{ @"kind": @0, @"text": txt, @"slot": @"188.8W", @"name": @"整机功率", @"value": txt }];
                break;
            }
            case MGStatusExtraFanRPM: {
                double r = s.fans.count > 0 ? s.fans.fan[0].actualRPM : NAN;
                NSString *txt;
                if (isnan(r)) txt = @"—rpm";
                else if (r >= 1000) txt = [NSString stringWithFormat:@"%.1fk", r / 1000.0];
                else txt = [NSString stringWithFormat:@"%.0f", r];
                [extras addObject:@{ @"kind": @0, @"text": txt, @"slot": @"—rpm", @"name": @"风扇转速", @"value": txt }];
                break;
            }
            case MGStatusExtraMemoryUsed: {
                double pct = s.memory.total ? (double)s.memory.used / (double)s.memory.total * 100.0 : 0;
                NSString *txt = [NSString stringWithFormat:@"%.0f%%", pct];
                [extras addObject:@{ @"kind": @0, @"text": txt, @"slot": @"100%", @"name": @"内存占用", @"value": txt }];
                break;
            }
            case MGStatusExtraMemoryPressure: {
                double pct = isnan(s.memory.pressurePct) ? 0 : s.memory.pressurePct * 100.0;
                NSString *txt = [NSString stringWithFormat:@"%.0f%%", pct];
                [extras addObject:@{ @"kind": @0, @"text": txt, @"slot": @"100%", @"name": @"内存压力", @"value": txt }];
                break;
            }
            case MGStatusExtraLoad: {
                NSString *txt = isnan(s.load1) ? @"—" : [NSString stringWithFormat:@"%.2f", s.load1];
                [extras addObject:@{ @"kind": @0, @"text": txt, @"slot": @"188.88", @"name": @"系统负载", @"value": txt }];
                break;
            }
            case MGStatusExtraNet: {
                double d = s.net.downBps, u = s.net.upBps;
                BOOL up = (!isnan(u) && (isnan(d) || u > d));
                double v = up ? u : d;
                NSString *txt;
                if (isnan(v) || v < 0) {
                    txt = @"—";
                } else {
                    NSString *arrow = up ? @"↑" : @"↓";
                    if (v >= 1024.0 * 1024.0 * 1024.0)
                        txt = [NSString stringWithFormat:@"%@%.1fG", arrow, v / (1024.0 * 1024.0 * 1024.0)];
                    else if (v >= 1024.0 * 1024.0) {
                        double mb = v / (1024.0 * 1024.0);
                        // 100M 以上取整，保证 4 位以内，固定槽宽不会被极端读数撑破
                        txt = mb >= 100.0 ? [NSString stringWithFormat:@"%@%.0fM", arrow, mb]
                                          : [NSString stringWithFormat:@"%@%.1fM", arrow, mb];
                    }
                    else if (v >= 1024.0)
                        txt = [NSString stringWithFormat:@"%@%.0fK", arrow, v / 1024.0];
                    else
                        txt = [NSString stringWithFormat:@"%@%.0fB", arrow, v];
                }
                [extras addObject:@{ @"kind": @0, @"text": txt, @"slot": @"↑888.8M", @"name": @"网络速率", @"value": txt }];
                break;
            }
            default: break;
        }
    }
    // 安全上限：掩码里万一有 > 4 项（手改 defaults / 旧数据），只取前 4 个
    if ((int)extras.count > kMGMaxStatusExtras) {
        [extras removeObjectsInRange:NSMakeRange(kMGMaxStatusExtras, extras.count - kMGMaxStatusExtras)];
    }

    CGFloat scale = _statusItem.button.window.backingScaleFactor;
    if (scale <= 0) scale = NSScreen.mainScreen.backingScaleFactor;
    if (scale <= 0) scale = 2.0;
    NSString *appMatch = [NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:
                          @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
    BOOL menuDark = [appMatch isEqualToString:NSAppearanceNameDarkAqua];

    // 第一段数字：跟胶囊液柱同义（压力% / 占用% / 功率 / 温度）
    // ringSlotText 给每一档预留最宽占位，避免数字两位/三位变化时整块菜单栏伸缩。
    NSString *ringText = @"";
    NSString *ringSlotText = @"";
    switch (_mode) {
        case MGStatusModePower:
            ringText = isnan(s.power.wallW) ? @"—W"
                     : [NSString stringWithFormat:@"%.1fW", s.power.wallW];
            ringSlotText = @"888.8W";
            break;
        case MGStatusModeTemp: {
            MGTempStat p = s.tempStats.group[0], e = s.tempStats.group[1];
            double t = p.count ? p.avg : s.temps.cpuP;
            if (e.count && (isnan(t) || e.avg > t)) t = e.avg;
            ringText = isnan(t) ? @"—°" : [NSString stringWithFormat:@"%.0f°", t];
            ringSlotText = @"188°";
            break;
        }
        case MGStatusModeMemoryUsed: {
            double pct = s.memory.total ? (double)s.memory.used / (double)s.memory.total * 100.0 : 0;
            ringText = [NSString stringWithFormat:@"%.0f%%", pct];
            ringSlotText = @"100%";
            break;
        }
        case MGStatusModeMemoryPressure: {
            double pct = isnan(s.memory.pressurePct) ? 0 : s.memory.pressurePct * 100.0;
            ringText = [NSString stringWithFormat:@"%.0f%%", pct];
            ringSlotText = @"100%";
            break;
        }
        case MGStatusModeIconOnly:
            ringText = @"";
            ringSlotText = @"";
            break;
        case MGStatusModeSystemCharge:
            ringText = s.battery.percent < 0 ? @"—"
                     : [NSString stringWithFormat:@"%d%%", s.battery.percent];
            ringSlotText = @"100%";
            break;
        case MGStatusModeHardwareCharge:
            ringText = isnan(s.battery.hardwarePercent) ? @"—"
                     : [NSString stringWithFormat:@"%.0f%%", s.battery.hardwarePercent];
            ringSlotText = @"100%";
            break;
        case MGStatusModeFanRPM: {
            double r = s.fans.count > 0 ? s.fans.fan[0].actualRPM : NAN;
            if (isnan(r)) {
                ringText = @"—rpm";
            } else if (r >= 1000) {
                ringText = [NSString stringWithFormat:@"%.1fk", r / 1000.0];
            } else {
                ringText = [NSString stringWithFormat:@"%.0f", r];
            }
            ringSlotText = @"—rpm";
            break;
        }
    }

    // 胶囊 + 主读数 + 多个副读数（温度计/纯文字混排）—— 全部画进一张图
    NSColor *customIconColor = _iconColorCustom ? _iconColor : nil;
    NSColor *customTextColor = _textColorCustom ? _textColor : nil;
    NSImage *img = MGStatusCompositeImageMultiColorsSlots(ringFrac, level, ringText, ringSlotText,
                                                          extras, kMGStatusIconSize, scale, menuDark,
                                                          [self statusBadge], _iconStyle,
                                                          customIconColor, customTextColor);
    NSMutableArray *desc = [NSMutableArray array];
    [desc addObject:[NSString stringWithFormat:@"内存压力 %@",
                     level >= 4 ? @"危急" : (level >= 2 ? @"偏紧" : @"正常")]];
    if (ringText.length) {
        NSString *label = (_mode == MGStatusModeSystemCharge) ? @"系统电量"
                        : (_mode == MGStatusModeHardwareCharge) ? @"硬件电量"
                        : (_mode == MGStatusModeFanRPM) ? @"风扇转速" : nil;
        [desc addObject:label ? [NSString stringWithFormat:@"%@ %@", label, ringText] : ringText];
    }
    for (NSDictionary *it in extras) {
        [desc addObject:[NSString stringWithFormat:@"%@ %@", it[@"name"], it[@"value"]]];
    }
    img.accessibilityDescription = [desc componentsJoinedByString:@"，"];
    {
        int b = [self statusBadge];
        NSString *why = [self badgeExplanationForBadge:b];
        _statusItem.button.toolTip = why
            ? [NSString stringWithFormat:@"%@ —— 点开面板看详情", why]
            : @"MonitorGent · 点击看详情，右键更多";
    }

    _statusItem.button.image = img;
    _statusItem.button.attributedTitle = [[NSAttributedString alloc] initWithString:@""];
    _statusItem.button.imagePosition = NSImageOnly;

    // 调试用：MG_DEBUG_STATUS=1 启动时打印状态项真实状态，排查「菜单栏只剩图标」类问题
    if (getenv("MG_DEBUG_STATUS")) {
        NSButton *b = _statusItem.button;
        NSMutableArray *vals = [NSMutableArray array];
        for (NSDictionary *it in extras) [vals addObject:it[@"text"]];
        NSLog(@"[MG] mode=%ld mask=0x%lx text='%@' extras='%@' img=%.1fx%.1f btn=%@ win=%@ visible=%d",
              (long)_mode, (unsigned long)_extraMask, ringText,
              [vals componentsJoinedByString:@" | "],
              b.image.size.width, b.image.size.height,
              NSStringFromRect(b.frame),
              b.window ? NSStringFromRect(b.window.frame) : @"(nil)",
              (int)_statusItem.visible);
    }
}

#pragma mark - 风扇诊断（只读，给测试者）

- (void)exportFanReport:(NSMenuItem *)sender {
    if (!_lastSnapshot) return;
    NSDateFormatter *stamp = [[NSDateFormatter alloc] init];
    stamp.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *name = [NSString stringWithFormat:@"MonitorGent-风扇诊断-%@.txt",
                      [stamp stringFromDate:[NSDate date]]];
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:
                      [@"Desktop" stringByAppendingPathComponent:name]];

    NSString *report = [MGFanControl diagnosticReportForSnapshot:_lastSnapshot
                                                           model:_lastSnapshot.modelIdentifier
                                                            chip:_lastSnapshot.chipName];
    NSError *err = nil;
    if (![report writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&err]) {
        NSAlert *a = [[NSAlert alloc] init];
        a.messageText = @"诊断报告没写成";
        a.informativeText = err.localizedDescription ?: @"未知原因";
        [a addButtonWithTitle:@"好"];
        [a runModal];
        return;
    }
    [[NSWorkspace sharedWorkspace] selectFile:path inFileViewerRootedAtPath:@""];
}

- (void)toggleFanProbe:(NSMenuItem *)sender {
    MGFanProbe *probe = [MGFanProbe shared];
    if (probe.isRecording) {
        [probe stopRecording];
        NSAlert *a = [[NSAlert alloc] init];
        a.messageText = @"已停止记录";
        a.informativeText = probe.currentPath ?: @"";
        [a addButtonWithTitle:@"好"];
        [a runModal];
    } else {
        [probe startRecording:300];
    }
}

- (void)openFanProbeDirectory:(NSMenuItem *)sender {
    NSString *dir = [MGFanProbe shared].directory;
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                             withIntermediateDirectories:YES attributes:nil error:NULL];
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:dir]];
}

#pragma mark - 页签显示（右键自定义）

/// 当前要显示的页（至少一页）
- (NSArray<NSNumber *> *)visiblePages {
    NSMutableArray *list = [NSMutableArray array];
    int fanCount = _lastSnapshot ? _lastSnapshot.fans.count : 0;
    for (NSNumber *n in MGDefaultPagesForFanCount(fanCount)) {
        if (![_hiddenPages containsObject:n]) [list addObject:n];
    }
    if (!list.count) [list addObject:@(MGPageOverview)];
    return list;
}

- (void)saveHiddenPages {
    NSArray *sorted = [_hiddenPages.allObjects sortedArrayUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
        return [a compare:b];
    }];
    [[NSUserDefaults standardUserDefaults] setObject:sorted forKey:kMGHiddenPagesKey];
}

- (void)applyPageVisibility {
    _panelView.visiblePages = [self visiblePages];
    if ([self isPanelShown]) [self resizePanelToFit];
    [self logVisiblePagesIfDebug];
}

/// 调试用：MG_DEBUG_PAGES=1 启动时打印当前可见页，排查「右键关掉某页没生效」类问题
- (void)logVisiblePagesIfDebug {
    if (!getenv("MG_DEBUG_PAGES")) return;
    NSMutableArray *names = [NSMutableArray array];
    for (NSNumber *n in [self visiblePages]) [names addObject:MGPageTitle((MGPage)n.integerValue)];
    NSLog(@"[MG] 可见页：%@（隐藏 %lu 页）",
          [names componentsJoinedByString:@"/"], (unsigned long)_hiddenPages.count);
}

/// 右键菜单里勾/取消某一页。最后一个可见页不允许关掉，否则面板就空了
- (void)togglePage:(NSMenuItem *)sender {
    NSNumber *n = @(sender.tag);
    if ([_hiddenPages containsObject:n]) {
        [_hiddenPages removeObject:n];
    } else {
        if ([self visiblePages].count <= 1) {
            NSBeep();
            return;
        }
        [_hiddenPages addObject:n];
    }
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kMGPagePrefsTouchedKey];
    [self saveHiddenPages];
    [self applyPageVisibility];
}

- (BOOL)hiddenPagesContains:(MGPage)page {
    return [_hiddenPages containsObject:@(page)];
}

- (void)showAllPages:(NSMenuItem *)sender {
    [_hiddenPages removeAllObjects];
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kMGPagePrefsTouchedKey];
    [self saveHiddenPages];
    [self applyPageVisibility];
}

/// 机型自适应：第一次运行时，若这台机器根本没有电池（Mac mini / Mac Studio / Mac Pro），
/// 直接把「电池」页收起来——台式机用户看那一页只有「无电池」三个字
- (void)autoHidePagesForThisMachine:(MGSnapshot *)snapshot {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey:kMGPagePrefsTouchedKey]) return;
    [defaults setBool:YES forKey:kMGPagePrefsTouchedKey];

    if (snapshot.battery.percent >= 0) return;      // 有电池，不动
    if ([_hiddenPages containsObject:@(MGPageBattery)]) return;

    [_hiddenPages addObject:@(MGPageBattery)];
    [self saveHiddenPages];
    [self applyPageVisibility];
}

#pragma mark - 右键菜单

- (void)showMenu {
    [self hideMainPanel];
    if (_menuPanel.isVisible) {
        [self closeMenuPanel];
        return;
    }
    [self closeMenuPanel];
    // 右键菜单打开时顺带强制重读一次蓝牙电量，保证随后的提醒/面板读数尽量新
    [[MGBluetoothMonitor shared] refreshNowForceBattery];

    NSPanel *panel = [self buildMainMenuPanel];
    _menuPanel = panel;

    NSStatusBarButton *button = _statusItem.button;
    NSWindow *btnWin = button.window;
    NSScreen *screen = btnWin.screen ?: NSScreen.mainScreen;
    NSRect vis = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1440, 900);
    NSSize sz = panel.frame.size;
    NSRect btn = btnWin ? btnWin.frame : NSMakeRect(NSMaxX(vis) - 40, 0, 24, 24);
    CGFloat x = NSMidX(btn) - sz.width / 2.0;
    x = MAX(NSMinX(vis) + 8, MIN(x, NSMaxX(vis) - sz.width - 8));
    CGFloat yTop = NSMinY(btn) - 5;
    CGFloat y = MAX(NSMinY(vis) + 8, yTop - sz.height);
    [panel setFrameOrigin:NSMakePoint(x, y)];

    [NSApp activateIgnoringOtherApps:YES];
    [panel makeKeyAndOrderFront:nil];
    [self installMenuPanelMonitors];
}

#pragma mark - 自绘右键面板

- (NSMenuItem *)mgSynthItemWithTag:(NSInteger)tag represented:(id)rep {
    NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:@"" action:NULL keyEquivalent:@""];
    it.tag = tag;
    it.representedObject = rep;
    return it;
}

static NSArray<NSArray *> *MGMenuModes(void) {
    return @[
        @[@"内存占用 %", @(MGStatusModeMemoryUsed)],
        @[@"内存压力 %", @(MGStatusModeMemoryPressure)],
        @[@"整机功率",   @(MGStatusModePower)],
        @[@"CPU 温度",   @(MGStatusModeTemp)],
        @[@"仅图标",     @(MGStatusModeIconOnly)],
        @[@"系统电量 %", @(MGStatusModeSystemCharge)],
        @[@"硬件电量 %", @(MGStatusModeHardwareCharge)],
        @[@"风扇转速",   @(MGStatusModeFanRPM)],
    ];
}

static NSString *MGStatusExtraTitle(MGStatusExtra e) {
    switch (e) {
        case MGStatusExtraCPUTemp: return @"CPU 温度";
        case MGStatusExtraBatteryTemp: return @"电池温度";
        case MGStatusExtraGPUTemp: return @"GPU 温度";
        case MGStatusExtraMemoryTemp: return @"内存温度";
        case MGStatusExtraSSDTemp: return @"SSD 温度";
        case MGStatusExtraPower: return @"整机功率";
        case MGStatusExtraFanRPM: return @"风扇转速";
        case MGStatusExtraMemoryUsed: return @"内存占用 %";
        case MGStatusExtraMemoryPressure: return @"内存压力 %";
        case MGStatusExtraLoad: return @"系统负载";
        case MGStatusExtraNet: return @"网络速率";
        default: return @"无";
    }
}

/// 副读数分组：@[组标题(空=无), @[ @[标题, tag], ... ]]
static NSArray<NSArray *> *MGMenuExtraSections(void) {
    return @[
        @[@"", @[ @[@"无", @(MGStatusExtraNone)] ]],
        @[@"温度", @[
            @[@"CPU 温度", @(MGStatusExtraCPUTemp)],
            @[@"电池温度", @(MGStatusExtraBatteryTemp)],
            @[@"GPU 温度", @(MGStatusExtraGPUTemp)],
            @[@"内存温度", @(MGStatusExtraMemoryTemp)],
            @[@"SSD 温度", @(MGStatusExtraSSDTemp)],
        ]],
        @[@"性能与功耗", @[
            @[@"整机功率", @(MGStatusExtraPower)],
            @[@"风扇转速", @(MGStatusExtraFanRPM)],
            @[@"系统负载", @(MGStatusExtraLoad)],
        ]],
        @[@"内存", @[
            @[@"内存占用 %", @(MGStatusExtraMemoryUsed)],
            @[@"内存压力 %", @(MGStatusExtraMemoryPressure)],
        ]],
        @[@"网络", @[ @[@"网络速率", @(MGStatusExtraNet)] ]],
    ];
}

/// 该副读数在本机是否有数据来源（无电池 / 无风扇 / 无对应温度传感器时置灰不可选）
static BOOL MGStatusExtraAvailable(MGStatusExtra e, MGSnapshot *s) {
    if (e == MGStatusExtraNone) return YES;
    if (!s) return YES;
    switch (e) {
        case MGStatusExtraBatteryTemp:
            return s.battery.percent >= 0 || s.temps.battery != s.temps.battery || s.tempStats.group[3].count > 0;
        case MGStatusExtraFanRPM:
            return s.fans.count > 0;
        case MGStatusExtraGPUTemp:
            return !isnan(s.temps.gpu) || s.tempStats.group[2].count > 0;
        case MGStatusExtraMemoryTemp:
            return !isnan(s.temps.memoryIO) || s.tempStats.group[5].count > 0;
        case MGStatusExtraSSDTemp:
            return !isnan(s.temps.ssd) || s.tempStats.group[4].count > 0;
        default:
            return YES;
    }
}

- (NSPanel *)mgMakeMenuPanelWithWidth:(CGFloat)w height:(CGFloat)h {
    NSPanel *p = [[MGMenuPanel alloc] initWithContentRect:NSMakeRect(0, 0, w, h)
                                                 styleMask:NSWindowStyleMaskBorderless
                                                   backing:NSBackingStoreBuffered
                                                     defer:NO];
    p.opaque = NO;                       // 窗口透明，卡片自己画实心
    p.backgroundColor = [NSColor clearColor];
    p.hasShadow = YES;
    p.level = NSPopUpMenuWindowLevel;    // 盖过普通窗口与状态栏
    p.hidesOnDeactivate = NO;
    p.movableByWindowBackground = NO;
    p.releasedWhenClosed = NO;
    p.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                           NSWindowCollectionBehaviorFullScreenAuxiliary |
                           NSWindowCollectionBehaviorStationary;
    p.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    MGMenuCardView *root = [[MGMenuCardView alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
    p.contentView = root;
    return p;
}

- (NSString *)mgHeaderText {
    MGSnapshot *s = _lastSnapshot;
    if (!s) return @"正在采集…";
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (!isnan(s.power.wallW)) [parts addObject:[NSString stringWithFormat:@"%.1f W", s.power.wallW]];
    MGTempStat ps = s.tempStats.group[0], es = s.tempStats.group[1];
    double t = ps.count ? ps.avg : NAN;
    if (es.count && (isnan(t) || es.avg > t)) t = es.avg;
    if (!isnan(t)) [parts addObject:[NSString stringWithFormat:@"CPU %.0f°", t]];
    if (s.memory.total) {
        [parts addObject:[NSString stringWithFormat:@"内存 %.0f%%",
                          (double)s.memory.used / (double)s.memory.total * 100.0]];
    }
    return parts.count ? [parts componentsJoinedByString:@"  ·  "] : @"MonitorGent";
}

- (MGMenuRowView *)mgAddRowTo:(NSView *)root y:(CGFloat *)yPtr
                        width:(CGFloat)w height:(CGFloat)h
                        title:(NSString *)title symbol:(NSString *)symbol detail:(NSString *)detail {
    MGMenuRowView *row = [[MGMenuRowView alloc] initWithFrame:NSMakeRect(12, *yPtr, w - 24, h)];
    row.title = title;
    row.symbol = symbol;
    row.detail = detail;
    row.enabled = YES;
    [root addSubview:row];
    *yPtr += h;
    return row;
}

- (void)mgAddSepTo:(NSView *)root y:(CGFloat *)yPtr width:(CGFloat)w height:(CGFloat)h {
    [root addSubview:[[MGMenuSeparatorView alloc] initWithFrame:NSMakeRect(12, *yPtr, w - 24, h)]];
    *yPtr += h;
}

/// 右键主面板里「菜单栏副读数」右侧摘要：无 / 单项名 / 首项 +N
- (NSString *)extraMaskDetail {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (int e = (int)MGStatusExtraCPUTemp; e <= (int)MGStatusExtraNet; e++) {
        if (_extraMask & (1 << (e - 1))) [names addObject:MGStatusExtraTitle((MGStatusExtra)e)];
    }
    if (names.count == 0) return @"无";
    if (names.count == 1) return names[0];
    return [NSString stringWithFormat:@"%@ 等 %lu 项", names[0], (unsigned long)names.count];
}

#pragma mark - 菜单栏颜色设置

- (NSString *)iconColorSummaryDetail {
    return _iconColorCustom ? MGColorLabel(_iconColor) : @"跟随状态";
}

- (NSString *)textColorSummaryDetail {
    return _textColorCustom ? MGColorLabel(_textColor) : @"跟随系统";
}

- (NSColor *)defaultMenuTextColor {
    NSString *appMatch = [NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:
                          @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
    BOOL dark = [appMatch isEqualToString:NSAppearanceNameDarkAqua];
    return dark ? [NSColor colorWithWhite:0.96 alpha:1.0]
                : [NSColor colorWithWhite:0.12 alpha:1.0];
}

- (void)saveStatusColors {
    NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
    [d setBool:_iconColorCustom forKey:kMGIconColorCustomKey];
    [d setBool:_textColorCustom forKey:kMGTextColorCustomKey];
    if (_iconColor) [d setObject:MGColorStoreDict(_iconColor) forKey:kMGIconColorValueKey];
    if (_textColor) [d setObject:MGColorStoreDict(_textColor) forKey:kMGTextColorValueKey];
}

- (void)applyStatusColors {
    if (_lastSnapshot) [self updateStatusTitle:_lastSnapshot];
    MGMenuRowView *ir = _iconColorSummaryRow;
    if (ir) ir.detail = [self iconColorSummaryDetail];
    MGMenuRowView *tr = _textColorSummaryRow;
    if (tr) tr.detail = [self textColorSummaryDetail];
}

- (void)setIconColorCustom:(BOOL)custom color:(NSColor *)color {
    _iconColorCustom = custom;
    if (color) _iconColor = [color colorUsingColorSpace:[NSColorSpace sRGBColorSpace]] ?: color;
    [self saveStatusColors];
    [self applyStatusColors];
}

- (void)setTextColorCustom:(BOOL)custom color:(NSColor *)color {
    _textColorCustom = custom;
    if (color) _textColor = [color colorUsingColorSpace:[NSColorSpace sRGBColorSpace]] ?: color;
    [self saveStatusColors];
    [self applyStatusColors];
}

- (void)openColorPanelForIcon:(BOOL)isIcon {
    _colorPanelIsIcon = isIcon;
    NSColor *current;
    if (isIcon) {
        current = (_iconColorCustom && _iconColor) ? _iconColor : MGPressureRingColor(1);
    } else {
        current = (_textColorCustom && _textColor) ? _textColor : [self defaultMenuTextColor];
    }
    NSColorPanel *panel = [NSColorPanel sharedColorPanel];
    panel.showsAlpha = NO;
    panel.color = current;
    panel.target = self;
    panel.action = @selector(statusColorPanelChanged:);
    panel.continuous = YES;
    [NSApp activateIgnoringOtherApps:YES];
    [panel orderFront:nil];
}

- (void)statusColorPanelChanged:(NSColorPanel *)sender {
    NSColor *c = [sender.color colorUsingColorSpace:[NSColorSpace sRGBColorSpace]] ?: sender.color;
    if (!c) return;
    if (_colorPanelIsIcon) [self setIconColorCustom:YES color:c];
    else [self setTextColorCustom:YES color:c];
}

/// 右键「蓝牙电量提醒」主行摘要
- (NSString *)btAlertSummaryDetail {
    if (![MGBluetoothMonitor lowBatteryAlertsEnabled]) return @"已关闭";
    return [NSString stringWithFormat:@"≤ %d%%", [MGBluetoothMonitor lowBatteryThreshold]];
}

- (void)syncBTAlertSummary {
    MGMenuRowView *row = _btAlertSummaryRow;
    if (row) row.detail = [self btAlertSummaryDetail];
}

- (void)setBTAlertsEnabled:(BOOL)on {
    [MGBluetoothMonitor setLowBatteryAlertsEnabled:on];
    [[MGBluetoothMonitor shared] reloadLowBatterySettings];
    [self syncBTAlertSummary];
}

- (void)setBTAlertThreshold:(int)pct {
    [MGBluetoothMonitor setLowBatteryThreshold:pct];
    [[MGBluetoothMonitor shared] reloadLowBatterySettings];
    [self syncBTAlertSummary];
}

/// 自定义阈值：1–99 的整数，保存到 NSUserDefaults
- (void)promptCustomBTThreshold {
    [self closeMenuPanel];
    [NSApp activateIgnoringOtherApps:YES];
    int current = [MGBluetoothMonitor lowBatteryThreshold];
    BOOL invalid = NO;
    while (YES) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"自定义蓝牙低电量阈值";
        alert.informativeText = invalid
            ? @"请输入 1–99 之间的整数百分比。"
            : [NSString stringWithFormat:@"设备电量 ≤ 设定值时会提醒充电（当前 %d%%）。", current];
        [alert addButtonWithTitle:@"保存"];
        [alert addButtonWithTitle:@"取消"];
        alert.alertStyle = NSAlertStyleInformational;
        NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 96, 24)];
        field.stringValue = [NSString stringWithFormat:@"%d", current];
        field.alignment = NSTextAlignmentRight;
        alert.accessoryView = field;
        alert.window.initialFirstResponder = field;
        if ([alert runModal] != NSAlertFirstButtonReturn) return;
        NSString *raw = [field.stringValue stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
        BOOL digitsOnly = raw.length > 0 && [raw rangeOfCharacterFromSet:nonDigits].location == NSNotFound;
        NSInteger v = raw.integerValue;
        if (digitsOnly && v >= 1 && v <= 99) {
            [self setBTAlertThreshold:(int)v];
            return;
        }
        invalid = YES;
    }
}

/// 主面板：顶部状态行 + 打开面板 + 三个分组入口（子面板）+ 开机自启 / Finder / 退出
- (NSPanel *)buildMainMenuPanel {
    const CGFloat W = 276, pad = 12, inner = W - pad * 2;
    const CGFloat headerH = 44, sepH = 15, rowH = 32, footerH = 22, topPad = 10, botPad = 8;
    int fanCount = _lastSnapshot ? (int)_lastSnapshot.fans.count : 0;
    NSInteger nRows = 1 + 1 + 7 + (fanCount > 0 ? 1 : 0) + 2 + 1;
    NSInteger nSeps = 4;
    CGFloat H = topPad + headerH + nSeps * sepH + nRows * rowH + footerH + botPad;
    NSPanel *panel = [self mgMakeMenuPanelWithWidth:W height:H];
    NSView *root = panel.contentView;
    CGFloat y = topPad;
    __weak typeof(self) weakSelf = self;

    // 顶部状态行：呼吸圆点 + 读数 + 状态说明
    MGMenuHeaderView *header = [[MGMenuHeaderView alloc] initWithFrame:NSMakeRect(pad, y, inner, headerH)];
    header.text = [self mgHeaderText];
    int badge = [self statusBadge];
    NSString *why = [self badgeExplanationForBadge:badge];
    header.subtitle = why.length ? why : @"内存压力正常 · 运行良好";
    header.tone = badge == 1 ? 2 : (badge == 2 ? 1 : 0);
    [root addSubview:header];
    y += headerH;
    [self mgAddSepTo:root y:&y width:W height:sepH];

    MGMenuRowView *open = [self mgAddRowTo:root y:&y width:W height:rowH
                                     title:@"打开面板" symbol:@"macwindow" detail:nil];
    open.onActivate = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [s closeMenuPanel];
        if (![s isPanelShown]) [s togglePopover];
    };

    // ---- 检查更新（只谈版本，不暴露仓库信息）
    // 点击后不关闭面板：原地显示 检查中… / 已是最新 / 发现 vX·点此更新 / 检查失败·点此重试，
    // 靠 MGUpdate.onChange 实时刷新行内容；只有在「发现新版本/安装失败」需要真正执行更新时才收起面板。
    MGUpdate *upd = [MGUpdate shared];
    MGMenuRowView *updRow = [self mgAddRowTo:root y:&y width:W height:rowH
                                       title:@"检查更新" symbol:@"arrow.down.circle" detail:nil];
    __weak MGMenuRowView *wUpdRow = updRow;
    void (^syncUpdateRow)(void) = ^{
        MGMenuRowView *r = wUpdRow;
        if (!r) return;
        MGUpdate *u = [MGUpdate shared];
        NSString *title = @"检查更新";
        NSString *detail = nil;
        NSInteger tone = 0;
        BOOL dot = NO, enabled = YES;
        switch (u.status) {
            case MGUpdateStatusChecking:
                detail = @"检查中…";
                enabled = NO;
                break;
            case MGUpdateStatusUpToDate:
                detail = @"已是最新";
                tone = 1;
                break;
            case MGUpdateStatusAvailable:
                title = [NSString stringWithFormat:@"更新到 v%@", u.latestVersion ?: @"新版本"];
                detail = @"点此下载安装";
                tone = 2;
                dot = YES;
                break;
            case MGUpdateStatusFailed:
                detail = @"检查失败 · 点此重试";
                tone = 3;
                break;
            case MGUpdateStatusDownloading:
                detail = [NSString stringWithFormat:@"下载中 %.0f%%", u.progress * 100];
                enabled = NO;
                break;
            case MGUpdateStatusInstalling:
                detail = @"正在安装…";
                enabled = NO;
                break;
            case MGUpdateStatusInstallFailed:
                detail = @"更新失败 · 点此重试";
                tone = 3;
                break;
            case MGUpdateStatusIdle:
            default:
                detail = [NSString stringWithFormat:@"当前 v%@", u.currentVersion];
                break;
        }
        r.title = title;
        r.detail = detail;
        r.detailTone = tone;
        r.accentDot = dot;
        r.enabled = enabled;
    };
    syncUpdateRow();
    updRow.onActivate = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        MGUpdate *u = [MGUpdate shared];
        switch (u.status) {
            case MGUpdateStatusAvailable:
                // 这时才需要收起面板并弹确认框，进入下载/安装流程
                [s closeMenuPanel];
                u.onChange = nil;
                [s confirmAndUpdate:u];
                break;
            case MGUpdateStatusInstallFailed:
                [s closeMenuPanel];
                u.onChange = nil;
                [u startUpdate];
                break;
            case MGUpdateStatusChecking:
            case MGUpdateStatusDownloading:
            case MGUpdateStatusInstalling:
                break;
            case MGUpdateStatusUpToDate:
            case MGUpdateStatusFailed:
            case MGUpdateStatusIdle:
            default:
                // 留在面板里：先立刻变「检查中…」，结果出来由 onChange 原地刷新
                [u checkNow];
                syncUpdateRow();
                break;
        }
    };
    // MGUpdate 的 onChange 只有一个槽位；菜单重建时重绑到最新那一行（弱引用，面板关掉自动失效）
    upd.onChange = syncUpdateRow;
    [self mgAddSepTo:root y:&y width:W height:sepH];

    // ---- 菜单栏显示 ----
    NSString *modeTitle = @"";
    for (NSArray *pair in MGMenuModes()) {
        if ([pair[1] integerValue] == _mode) { modeTitle = pair[0]; break; }
    }
    MGMenuRowView *menubarRow = [self mgAddRowTo:root y:&y width:W height:rowH
                                           title:@"菜单栏主读数" symbol:@"menubar.rectangle" detail:modeTitle];
    menubarRow.hasSubmenu = YES;
    __weak MGMenuRowView *wMenubarRow = menubarRow;
    menubarRow.onActivate = ^{ [weakSelf toggleMenuFlyoutForKind:0 fromRow:wMenubarRow]; };

    // ---- 菜单栏副读数 ----
    MGMenuRowView *extraRow = [self mgAddRowTo:root y:&y width:W height:rowH
                                         title:@"菜单栏副读数" symbol:@"textformat" detail:[self extraMaskDetail]];
    extraRow.hasSubmenu = YES;
    __weak MGMenuRowView *wExtraRow = extraRow;
    extraRow.onActivate = ^{ [weakSelf toggleMenuFlyoutForKind:4 fromRow:wExtraRow]; };

    // ---- 菜单栏图标颜色 / 字体颜色（分别自定义）
    MGMenuRowView *iconColorRow = [self mgAddRowTo:root y:&y width:W height:rowH
                                             title:@"菜单栏图标颜色" symbol:@"circle.lefthalf.filled"
                                            detail:[self iconColorSummaryDetail]];
    iconColorRow.hasSubmenu = YES;
    _iconColorSummaryRow = iconColorRow;
    __weak MGMenuRowView *wIconColorRow = iconColorRow;
    iconColorRow.onActivate = ^{ [weakSelf toggleMenuFlyoutForKind:6 fromRow:wIconColorRow]; };

    MGMenuRowView *textColorRow = [self mgAddRowTo:root y:&y width:W height:rowH
                                             title:@"菜单栏字体颜色" symbol:@"character"
                                            detail:[self textColorSummaryDetail]];
    textColorRow.hasSubmenu = YES;
    _textColorSummaryRow = textColorRow;
    __weak MGMenuRowView *wTextColorRow = textColorRow;
    textColorRow.onActivate = ^{ [weakSelf toggleMenuFlyoutForKind:7 fromRow:wTextColorRow]; };

    // ---- 面板显示 ----
    NSString *styleTitle = @"玻璃";
    switch (_style) {
        case MGStyleSolid: styleTitle = @"实心"; break;
        case MGStyleInk:   styleTitle = @"轻墨托底"; break;
        case MGStyleCard:  styleTitle = @"卡片托底"; break;
        case MGStyleMist:  styleTitle = @"轻雾玻璃"; break;
        default: break;
    }
    NSString *panelDetail = [NSString stringWithFormat:@"%lu 页 · %@",
                             (unsigned long)[self visiblePages].count, styleTitle];
    MGMenuRowView *panelRow = [self mgAddRowTo:root y:&y width:W height:rowH
                                         title:@"面板显示" symbol:@"rectangle.grid.1x2" detail:panelDetail];
    panelRow.hasSubmenu = YES;
    __weak MGMenuRowView *wPanelRow = panelRow;
    panelRow.onActivate = ^{ [weakSelf toggleMenuFlyoutForKind:1 fromRow:wPanelRow]; };

    // ---- 历史与告警 ----
    NSString *alertState = _alerts.recordEnabled
        ? (_alerts.notifyEnabled ? @"记录 · 通知" : @"仅记录")
        : @"已静音";
    MGMenuRowView *histRow = [self mgAddRowTo:root y:&y width:W height:rowH
                                        title:@"历史与告警" symbol:@"clock.arrow.circlepath" detail:alertState];
    histRow.hasSubmenu = YES;
    __weak MGMenuRowView *wHistRow = histRow;
    histRow.onActivate = ^{ [weakSelf toggleMenuFlyoutForKind:2 fromRow:wHistRow]; };

    // ---- 蓝牙电量提醒（开关 + 阈值 + 测试）
    MGMenuRowView *btAlertRow = [self mgAddRowTo:root y:&y width:W height:rowH
                                          title:@"蓝牙电量提醒" symbol:@"bell.badge"
                                         detail:[self btAlertSummaryDetail]];
    btAlertRow.hasSubmenu = YES;
    _btAlertSummaryRow = btAlertRow;
    __weak MGMenuRowView *wBTAlertRow = btAlertRow;
    btAlertRow.onActivate = ^{ [weakSelf toggleMenuFlyoutForKind:5 fromRow:wBTAlertRow]; };

    // ---- 风扇诊断（只有真装了风扇的机器才出现）----
    if (fanCount > 0) {
        NSString *fanDetail = [MGFanProbe shared].isRecording ? @"记录中" : @"只读";
        MGMenuRowView *fanRow = [self mgAddRowTo:root y:&y width:W height:rowH
                                           title:@"风扇诊断" symbol:@"fanblades" detail:fanDetail];
        fanRow.hasSubmenu = YES;
            __weak MGMenuRowView *wFanRow = fanRow;
        fanRow.onActivate = ^{ [weakSelf toggleMenuFlyoutForKind:3 fromRow:wFanRow]; };
    }
    [self mgAddSepTo:root y:&y width:W height:sepH];

    MGMenuRowView *autostart = [self mgAddRowTo:root y:&y width:W height:rowH
                                          title:@"开机自启" symbol:@"power.circle" detail:nil];
    autostart.showCheck = YES;
    autostart.checked = [self autostartEnabled];
    autostart.onActivate = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [s closeMenuPanel];
        [s toggleAutostart:nil];
    };

    MGMenuRowView *reveal = [self mgAddRowTo:root y:&y width:W height:rowH
                                       title:@"在 Finder 中显示" symbol:@"folder" detail:nil];
    reveal.onActivate = ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        [s closeMenuPanel];
        [s revealInFinder:nil];
    };
    [self mgAddSepTo:root y:&y width:W height:sepH];

    MGMenuRowView *quit = [self mgAddRowTo:root y:&y width:W height:rowH
                                     title:@"退出 MonitorGent" symbol:@"power" detail:nil];
    quit.destructive = YES;
    quit.onActivate = ^{ [NSApp terminate:nil]; };

    NSString *ver = [NSBundle mainBundle].infoDictionary[@"CFBundleShortVersionString"] ?: @"";
    MGMenuSectionLabel *footer = [[MGMenuSectionLabel alloc] initWithFrame:NSMakeRect(pad, y, inner, footerH)];
    footer.text = [NSString stringWithFormat:@"MonitorGent %@", ver];
    footer.centered = YES;
    [root addSubview:footer];
    y += footerH;

    return panel;
}

/// 子面板（右侧或左侧飞出）：分组选项全部平铺 + 分组小标题
- (NSPanel *)buildSubmenuPanelForKind:(NSInteger)kind width:(CGFloat)W {
    const CGFloat pad = 12, inner = W - pad * 2, rowH = 30, secH = 22, sepH = 13, topPad = 8, botPad = 8;
    NSPanel *panel = [self mgMakeMenuPanelWithWidth:W height:900];
    NSView *root = panel.contentView;
    __block CGFloat y = topPad;
    __weak typeof(self) weakSelf = self;
    int fanCount = _lastSnapshot ? (int)_lastSnapshot.fans.count : 0;

    void (^addSep)(void) = ^{
        [root addSubview:[[MGMenuSeparatorView alloc] initWithFrame:NSMakeRect(pad, y, inner, sepH)]];
        y += sepH;
    };
    void (^addSection)(NSString *) = ^(NSString *t) {
        MGMenuSectionLabel *l = [[MGMenuSectionLabel alloc] initWithFrame:NSMakeRect(pad, y, inner, secH)];
        l.text = t;
        [root addSubview:l];
        y += secH;
    };
    MGMenuRowView *(^addRow)(NSString *, NSString *, NSString *) =
        ^MGMenuRowView *(NSString *title, NSString *sym, NSString *detail) {
        MGMenuRowView *r = [[MGMenuRowView alloc] initWithFrame:NSMakeRect(pad, y, inner, rowH)];
        r.title = title;
        r.symbol = sym;
        r.detail = detail;
        r.enabled = YES;
        [root addSubview:r];
        y += rowH;
        return r;
    };

    if (kind == 0) {
        // 菜单栏主读数 / 图标样式 / 刷新间隔
        addSection(@"主读数");
        for (NSArray *pair in MGMenuModes()) {
            NSInteger tag = [pair[1] integerValue];
            MGMenuRowView *r = addRow(pair[0], nil, nil);
            r.showCheck = YES;
            r.checked = ((NSInteger)_mode == tag);
            if (tag == MGStatusModeFanRPM && fanCount <= 0) r.enabled = NO;
            r.onActivate = ^{
                __strong typeof(weakSelf) s = weakSelf; if (!s) return;
                [s closeMenuPanel];
                [s changeMode:[s mgSynthItemWithTag:tag represented:nil]];
            };
        }
        addSep();
        addSection(@"图标样式");
        for (NSArray *pair in @[@[@"胶囊液柱", @(MGGaugeStylePill)], @[@"空心圆环", @(MGGaugeStyleRing)]]) {
            NSInteger tag = [pair[1] integerValue];
            MGMenuRowView *r = addRow(pair[0], nil, nil);
            r.showCheck = YES;
            r.checked = ((NSInteger)_iconStyle == tag);
            r.onActivate = ^{
                __strong typeof(weakSelf) s = weakSelf; if (!s) return;
                [s closeMenuPanel];
                [s changeIconStyle:[s mgSynthItemWithTag:tag represented:nil]];
            };
        }
        addSep();
        addSection(@"刷新间隔");
        for (NSNumber *sec in @[@0.5, @1.0, @2.0, @5.0]) {
            MGMenuRowView *r = addRow([NSString stringWithFormat:@"%.1f 秒", sec.doubleValue], nil, nil);
            r.showCheck = YES;
            r.checked = (fabs(_interval - sec.doubleValue) < 0.01);
            r.onActivate = ^{
                __strong typeof(weakSelf) s = weakSelf; if (!s) return;
                [s closeMenuPanel];
                [s changeInterval:[s mgSynthItemWithTag:0 represented:sec]];
            };
        }
    } else if (kind == 1) {
        // 面板显示
        addSection(@"显示的页面");
        NSUInteger visibleCount = [self visiblePages].count;
        for (NSNumber *n in MGDefaultPagesForFanCount(fanCount)) {
            MGPage pg = (MGPage)n.integerValue;
            BOOL on = ![self hiddenPagesContains:pg];
            MGMenuRowView *r = addRow(MGPageTitle(pg), nil, nil);
            r.showCheck = YES;
            r.checked = on;
            r.enabled = on ? (visibleCount > 1) : YES;
            r.onActivate = ^{
                __strong typeof(weakSelf) s = weakSelf; if (!s) return;
                [s closeMenuPanel];
                [s togglePage:[s mgSynthItemWithTag:pg represented:nil]];
            };
        }
        MGMenuRowView *all = addRow(@"全部显示", @"eye", nil);
        all.onActivate = ^{
            __strong typeof(weakSelf) s = weakSelf; if (!s) return;
            [s closeMenuPanel];
            [s showAllPages:nil];
        };
        addSep();
        addSection(@"外观");
        for (NSArray *pair in @[@[@"跟随系统", @(MGAppearanceSystem)],
                                @[@"浅色", @(MGAppearanceLight)],
                                @[@"深色", @(MGAppearanceDark)]]) {
            NSInteger tag = [pair[1] integerValue];
            MGMenuRowView *r = addRow(pair[0], nil, nil);
            r.showCheck = YES;
            r.checked = ((NSInteger)_appearance == tag);
            r.onActivate = ^{
                __strong typeof(weakSelf) s = weakSelf; if (!s) return;
                [s closeMenuPanel];
                [s changeAppearance:[s mgSynthItemWithTag:tag represented:nil]];
            };
        }
        addSep();
        addSection(@"面板材质");
        for (NSArray *pair in @[@[@"玻璃（半透明）", @(MGStyleGlass)],
                                @[@"实心（不透明）", @(MGStyleSolid)],
                                @[@"轻墨托底", @(MGStyleInk)],
                                @[@"卡片托底", @(MGStyleCard)],
                                @[@"轻雾玻璃", @(MGStyleMist)]]) {
            NSInteger tag = [pair[1] integerValue];
            MGMenuRowView *r = addRow(pair[0], nil, nil);
            r.showCheck = YES;
            r.checked = ((NSInteger)_style == tag);
            r.onActivate = ^{
                __strong typeof(weakSelf) s = weakSelf; if (!s) return;
                [s closeMenuPanel];
                [s changeStyle:[s mgSynthItemWithTag:tag represented:nil]];
            };
        }
    } else if (kind == 2) {
        // 历史与告警
        MGMenuRowView *openHist = addRow(@"打开「历史」页", @"clock", nil);
        openHist.onActivate = ^{
            __strong typeof(weakSelf) s = weakSelf; if (!s) return;
            [s closeMenuPanel];
            [s openHistoryPage:nil];
        };
        addSep();
        MGMenuRowView *rec = addRow(@"记录告警", nil, nil);
        rec.showCheck = YES;
        rec.checked = _alerts.recordEnabled;
        rec.onActivate = ^{
            __strong typeof(weakSelf) s = weakSelf; if (!s) return;
            [s closeMenuPanel];
            [s toggleAlertRecord:nil];
        };
        MGMenuRowView *noti = addRow(@"系统通知", nil, nil);
        noti.showCheck = YES;
        noti.checked = _alerts.notifyEnabled;
        noti.onActivate = ^{
            __strong typeof(weakSelf) s = weakSelf; if (!s) return;
            [s closeMenuPanel];
            [s toggleAlertNotify:nil];
        };
        MGMenuRowView *test = addRow(@"发送测试通知", @"bell.badge", nil);
        test.onActivate = ^{
            __strong typeof(weakSelf) s = weakSelf; if (!s) return;
            [s closeMenuPanel];
            [s sendTestNotification:nil];
        };
        MGMenuRowView *clear = addRow(@"清空告警记录", @"trash", nil);
        clear.onActivate = ^{
            __strong typeof(weakSelf) s = weakSelf; if (!s) return;
            [s closeMenuPanel];
            [s clearAlertEvents:nil];
        };
        addSep();
        MGMenuRowView *folder = addRow(@"打开历史文件夹", @"folder", nil);
        folder.onActivate = ^{
            __strong typeof(weakSelf) s = weakSelf; if (!s) return;
            [s closeMenuPanel];
            [s openHistoryFolder:nil];
        };
        MGMenuRowView *csv = addRow(@"复制历史 CSV", @"doc.on.doc", nil);
        csv.onActivate = ^{
            __strong typeof(weakSelf) s = weakSelf; if (!s) return;
            [s closeMenuPanel];
            [s copyHistoryCSV:nil];
        };
    } else if (kind == 6 || kind == 7) {
        // 菜单栏图标颜色 / 字体颜色：跟随默认 + 预设 + 系统拾色器
        BOOL isIcon = (kind == 6);
        BOOL custom = isIcon ? _iconColorCustom : _textColorCustom;
        NSColor *current = isIcon ? _iconColor : _textColor;
        NSArray<NSDictionary *> *presets = MGColorPresets();
        addSection(isIcon ? @"图标颜色" : @"字体颜色");

        __block __weak MGMenuRowView *wFollow = nil;
        __block __weak MGMenuRowView *wCustomRow = nil;

        MGMenuRowView *follow = addRow(isIcon ? @"跟随状态分色" : @"跟随系统",
                                       @"arrow.uturn.backward", custom ? nil : @"默认");
        follow.showCheck = YES;
        follow.checked = !custom;
        wFollow = follow;
        follow.onActivate = ^{
            __strong typeof(weakSelf) s = weakSelf; if (!s) return;
            if (isIcon) [s setIconColorCustom:NO color:nil];
            else [s setTextColorCustom:NO color:nil];
            MGMenuRowView *fr = wFollow;
            if (fr) {
                fr.checked = YES; fr.detail = @"默认";
                for (NSView *v in fr.superview.subviews) {
                    if ([v isKindOfClass:[MGMenuRowView class]] &&
                        [v.identifier hasPrefix:@"mg-color-preset-"]) {
                        ((MGMenuRowView *)v).checked = NO;
                    }
                }
            }
            MGMenuRowView *cr = wCustomRow;
            if (cr) { cr.checked = NO; cr.detail = nil; }
        };

        addSep();
        addSection(@"预设颜色");
        NSUInteger presetIdx = 0;
        for (NSDictionary *p in presets) {
            NSColor *col = p[@"color"];
            NSUInteger thisIdx = presetIdx++;
            MGMenuRowView *r = addRow(p[@"title"], @"circle.fill", nil);
            r.symbolColor = col;
            r.showCheck = YES;
            r.checked = custom && MGColorsClose(current, col);
            r.identifier = [NSString stringWithFormat:@"mg-color-preset-%lu", (unsigned long)thisIdx];
            __weak MGMenuRowView *wRow = r;
            r.onActivate = ^{
                __strong typeof(weakSelf) s = weakSelf; if (!s) return;
                if (isIcon) [s setIconColorCustom:YES color:col];
                else [s setTextColorCustom:YES color:col];
                MGMenuRowView *row = wRow;
                MGMenuRowView *fr = wFollow;
                if (fr) { fr.checked = NO; fr.detail = nil; }
                if (row) {
                    for (NSView *v in row.superview.subviews) {
                        if (![v isKindOfClass:[MGMenuRowView class]] ||
                            ![v.identifier hasPrefix:@"mg-color-preset-"]) continue;
                        NSUInteger i = [[v.identifier substringFromIndex:16] integerValue];
                        ((MGMenuRowView *)v).checked =
                            (i < presets.count && MGColorsClose(presets[i][@"color"], col));
                    }
                }
                MGMenuRowView *cr = wCustomRow;
                if (cr) { cr.checked = NO; cr.detail = MGColorHexString(col); }
            };
        }

        addSep();
        BOOL matchesPreset = custom && MGColorPresetName(current) != nil;
        MGMenuRowView *customRow = addRow(@"自定义颜色…", @"paintpalette",
                                          custom ? MGColorHexString(current) : nil);
        customRow.showCheck = YES;
        customRow.checked = custom && !matchesPreset;
        wCustomRow = customRow;
        customRow.onActivate = ^{
            __strong typeof(weakSelf) s = weakSelf; if (!s) return;
            [s closeMenuPanel];
            [s openColorPanelForIcon:isIcon];
        };
    } else if (kind == 5) {
        // 蓝牙电量提醒：开关 + 阈值预设 + 自定义 + 测试
        BOOL enabled = [MGBluetoothMonitor lowBatteryAlertsEnabled];
        int threshold = [MGBluetoothMonitor lowBatteryThreshold];
        addSection(@"蓝牙低电量提醒");
        MGMenuRowView *en = addRow(@"低电量提醒", @"bell.badge", enabled ? @"已开启" : @"已关闭");
        en.showCheck = YES;
        en.checked = enabled;
        __weak MGMenuRowView *wEn = en;
        en.onActivate = ^{
            __strong typeof(weakSelf) s = weakSelf; if (!s) return;
            MGMenuRowView *row = wEn;
            BOOL now = ![MGBluetoothMonitor lowBatteryAlertsEnabled];
            [s setBTAlertsEnabled:now];
            row.checked = now;
            row.detail = now ? @"已开启" : @"已关闭";
        };

        addSep();
        addSection(@"提醒阈值（电量 ≤ 此值时）");
        NSArray<NSNumber *> *presets = @[@10, @15, @20, @25, @30];
        NSMutableArray<MGMenuRowView *> *presetRows = [NSMutableArray array];
        __block __weak MGMenuRowView *wCustomRow = nil;
        BOOL isPreset = NO;
        for (NSNumber *p in presets) {
            if (p.intValue == threshold) isPreset = YES;
        }
        for (NSNumber *p in presets) {
            int pct = p.intValue;
            MGMenuRowView *r = addRow([NSString stringWithFormat:@"%d%%", pct], nil,
                                      pct == 20 ? @"默认" : nil);
            r.showCheck = YES;
            r.checked = (threshold == pct);
            [presetRows addObject:r];
            r.identifier = [NSString stringWithFormat:@"mg-bt-preset-%d", pct];
            __weak MGMenuRowView *wRow = r;
            r.onActivate = ^{
                __strong typeof(weakSelf) s = weakSelf; if (!s) return;
                [s setBTAlertThreshold:pct];
                MGMenuRowView *row = wRow;
                if (row) {
                    for (NSView *v in row.superview.subviews) {
                        if (![v isKindOfClass:[MGMenuRowView class]] ||
                            ![v.identifier hasPrefix:@"mg-bt-preset-"]) continue;
                        int val = [[v.identifier substringFromIndex:13] intValue];
                        ((MGMenuRowView *)v).checked = (val == pct);
                    }
                }
                MGMenuRowView *custom = wCustomRow;
                if (custom) { custom.checked = NO; custom.detail = nil; }
            };
        }
        MGMenuRowView *custom = addRow(@"自定义…", @"slider.horizontal.3",
                                       isPreset ? nil : [NSString stringWithFormat:@"%d%%", threshold]);
        custom.showCheck = YES;
        custom.checked = !isPreset;
        wCustomRow = custom;
        custom.onActivate = ^{
            __strong typeof(weakSelf) s = weakSelf; if (!s) return;
            [s promptCustomBTThreshold];
        };

        addSep();
        MGMenuRowView *test = addRow(@"发送测试提醒", @"paperplane", nil);
        test.onActivate = ^{
            __strong typeof(weakSelf) s = weakSelf; if (!s) return;
            [s closeMenuPanel];
            int pct = [MGBluetoothMonitor lowBatteryThreshold];
            MGBluetoothDevice *demo = [[MGBluetoothDevice alloc] init];
            demo.name = @"测试蓝牙设备";
            demo.address = @"com.wilkins.monitorgent.test";
            demo.batteryCombined = pct;
            [s handleLowBatteryAlert:demo
                              detail:[NSString stringWithFormat:@"电量仅剩 %d%%，请及时充电", pct]
                                 pct:pct];
        };
    } else if (kind == 4) {
        // 菜单栏副读数：多选（最多 kMGMaxStatusExtras 项），点一下即时生效、面板不关
        for (NSArray *sec in MGMenuExtraSections()) {
            NSString *secTitle = sec[0];
            if (secTitle.length) addSection(secTitle);
            for (NSArray *pair in sec[1]) {
                NSInteger tag = [pair[1] integerValue];
                MGMenuRowView *r = addRow(pair[0], nil, nil);
                r.showCheck = YES;
                r.checked = (tag > 0 && (_extraMask & MGStatusExtraBit((MGStatusExtra)tag)) != 0);
                r.enabled = MGStatusExtraAvailable((MGStatusExtra)tag, _lastSnapshot);
                __weak MGMenuRowView *wRow = r;
                r.onActivate = ^{
                    __strong typeof(weakSelf) s = weakSelf; if (!s) return;
                    NSInteger bit = MGStatusExtraBit((MGStatusExtra)tag);
                    if (bit == 0) return;
                    NSInteger newMask = s->_extraMask ^ bit;
                    if ((newMask & bit) && MGPopCount(newMask) > kMGMaxStatusExtras) {
                        NSBeep();   // 超过 4 项就不再叠加，避免菜单栏被挤爆
                        return;
                    }
                    s->_extraMask = newMask;
                    [[NSUserDefaults standardUserDefaults] setInteger:newMask forKey:kMGExtraMaskKey];
                    wRow.checked = (newMask & bit) != 0;
                    if (s->_lastSnapshot) [s updateStatusTitle:s->_lastSnapshot];
                };
            }
        }
    } else if (kind == 3) {
        // 风扇诊断
        BOOL recording = [MGFanProbe shared].isRecording;
        MGMenuRowView *dump = addRow(@"导出诊断报告…", @"square.and.arrow.up", nil);
        dump.onActivate = ^{
            __strong typeof(weakSelf) s = weakSelf; if (!s) return;
            [s closeMenuPanel];
            [s exportFanReport:nil];
        };
        MGMenuRowView *probe = addRow(recording ? @"停止记录" : @"记录 5 分钟…",
                                      @"record.circle", recording ? @"记录中" : nil);
        probe.onActivate = ^{
            __strong typeof(weakSelf) s = weakSelf; if (!s) return;
            [s closeMenuPanel];
            [s toggleFanProbe:nil];
        };
        MGMenuRowView *dir = addRow(@"打开记录目录", @"folder", nil);
        dir.onActivate = ^{
            __strong typeof(weakSelf) s = weakSelf; if (!s) return;
            [s closeMenuPanel];
            [s openFanProbeDirectory:nil];
        };
    }

    CGFloat H = y + botPad;
    [panel setFrame:NSMakeRect(0, 0, W, H) display:NO];
    return panel;
}

- (void)toggleMenuFlyoutForKind:(NSInteger)kind fromRow:(MGMenuRowView *)row {
    if (_menuFlyout && _menuFlyoutKind == kind) {
        [self closeMenuFlyout];
        return;
    }
    [self closeMenuFlyout];
    if (!_menuPanel) return;

    const CGFloat W = 250;
    NSPanel *flyout = [self buildSubmenuPanelForKind:kind width:W];
    NSRect mainF = _menuPanel.frame;
    NSRect rowInWin = [row convertRect:row.bounds toView:nil];
    CGFloat rowTopY = mainF.origin.y + NSMaxY(rowInWin);
    NSScreen *screen = _menuPanel.screen ?: NSScreen.mainScreen;
    NSRect vis = screen ? screen.visibleFrame : NSMakeRect(0, 0, 1440, 900);
    CGFloat fh = flyout.frame.size.height;
    CGFloat x = NSMaxX(mainF) + 2;
    if (x + W > NSMaxX(vis) - 6) x = NSMinX(mainF) - W - 2;
    CGFloat y = rowTopY + 4 - fh;
    y = MAX(NSMinY(vis) + 8, MIN(y, NSMaxY(vis) - fh - 8));
    [flyout setFrameOrigin:NSMakePoint(x, y)];

    _menuFlyout = flyout;
    _menuFlyoutKind = kind;
    row.active = YES;
    [flyout orderFront:nil];
}

- (void)closeMenuFlyout {
    if (_menuFlyout) {
        [_menuFlyout orderOut:nil];
        _menuFlyout = nil;
    }
    _menuFlyoutKind = -1;
    if (_menuPanel) {
        for (NSView *v in _menuPanel.contentView.subviews) {
            if ([v isKindOfClass:[MGMenuRowView class]]) ((MGMenuRowView *)v).active = NO;
        }
    }
}

- (void)closeMenuPanel {
    [self closeMenuFlyout];
    if (_menuPanel) {
        [_menuPanel orderOut:nil];
        _menuPanel = nil;
    }
    if (_menuGlobalMonitor) {
        [NSEvent removeMonitor:_menuGlobalMonitor];
        _menuGlobalMonitor = nil;
    }
    if (_menuLocalMonitor) {
        [NSEvent removeMonitor:_menuLocalMonitor];
        _menuLocalMonitor = nil;
    }
}

- (void)installMenuPanelMonitors {
    if (_menuGlobalMonitor) return;
    __weak typeof(self) weakSelf = self;
    _menuGlobalMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:
        (NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown)
        handler:^(NSEvent *event) {
            [weakSelf closeMenuPanel];
        }];
    _menuLocalMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:
        (NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskOtherMouseDown | NSEventMaskKeyDown)
        handler:^NSEvent *(NSEvent *event) {
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return event;
            if (event.type == NSEventTypeKeyDown) {
                if (event.keyCode == 53) {          // Esc
                    [s closeMenuPanel];
                    return nil;
                }
                return event;
            }
            if (!s->_menuPanel.isVisible) return event;
            NSPoint p = [NSEvent mouseLocation];
            if (NSPointInRect(p, s->_menuPanel.frame)) return event;
            if (s->_menuFlyout && NSPointInRect(p, s->_menuFlyout.frame)) return event;
            NSWindow *w = s->_statusItem.button.window;
            if (w && NSPointInRect(p, w.frame)) return event;
            [s closeMenuPanel];
            return event;
        }];
}

- (void)mgMenuAppResignedActive:(NSNotification *)note {
    [self closeMenuPanel];
    // 主面板不跟着失活关闭：点其他应用时由全局鼠标监听收起；后台启动/未抢到焦点时也能正常停留
}

#pragma mark - 睡眠 / 合盖前交还

/// 合盖、睡眠、关机前把控制权还给 macOS：醒来不抢、不带着「定速 20%」进睡眠。
/// 现在执行层还不能写 SMC，这一步只改状态机并记事件；等 helper 接上，同一处会顺带把目标值写回。
- (void)systemWillSleep:(NSNotification *)note {
    MGFanControl *fc = [MGFanControl shared];
    if (fc.dustActive) {
        // 除尘期间睡了：直接中止，别让醒来后还在满速
        [fc handbackToSystemWithReason:@"除尘中途系统睡眠"];
        return;
    }
    if (fc.mode != MGFanModeAuto) {
        [fc handbackToSystemWithReason:@"系统即将睡眠 / 合盖"];
        _fanHandedBackForSleep = YES;
    }
}

- (void)systemDidWake:(NSNotification *)note {
    // 睡眠期间采样不会更新：醒来先重置看门狗计时，避免一醒就被误判超时重建
    _samplerLastReplyAt = [NSDate timeIntervalSinceReferenceDate];
    _samplerStartedAt = _samplerLastReplyAt;
    if (!_fanHandedBackForSleep) return;
    _fanHandedBackForSleep = NO;
    // 醒来保持系统自动：刚醒的机器最烫，这时候接管定速反而是最糟的选择
    NSLog(@"[fan] 已唤醒，保持系统自动控制（不自动恢复接管）");
}

- (void)changeMode:(NSMenuItem *)sender {
    _mode = (MGStatusMode)sender.tag;
    [[NSUserDefaults standardUserDefaults] setInteger:_mode forKey:kMGModeKey];
    if (_lastSnapshot) [self updateStatusTitle:_lastSnapshot];
}

- (void)changeExtra:(NSMenuItem *)sender {
    _extra = (MGStatusExtra)sender.tag;
    _extraMask = MGStatusExtraBit(_extra);
    [[NSUserDefaults standardUserDefaults] setInteger:_extra forKey:kMGExtraKey];
    [[NSUserDefaults standardUserDefaults] setInteger:_extraMask forKey:kMGExtraMaskKey];
    if (_lastSnapshot) [self updateStatusTitle:_lastSnapshot];
}

- (void)changeIconStyle:(NSMenuItem *)sender {
    _iconStyle = (MGGaugeStyle)sender.tag;
    [[NSUserDefaults standardUserDefaults] setInteger:_iconStyle forKey:kMGIconStyleKey];
    if (_lastSnapshot) [self updateStatusTitle:_lastSnapshot];
}

- (void)changeInterval:(NSMenuItem *)sender {
    _interval = [sender.representedObject doubleValue];
    [[NSUserDefaults standardUserDefaults] setDouble:_interval forKey:kMGIntervalKey];
    _sampler.interval = _interval;
    NSTimeInterval ivNow = [NSDate timeIntervalSinceReferenceDate];
    _samplerStartedAt = ivNow;
    _samplerLastReplyAt = ivNow;
    _panelView.refreshText = [NSString stringWithFormat:@"%.1fs", _interval];
    _panelView.refreshInterval = _interval;
}

- (void)openIOPage:(id)sender {
    _panelView.page = MGPageIO;
    if (![self isPanelShown]) {
        [self togglePopover];
    } else {
        [self resizePanelToFit];
    }
}

/// 蓝牙设备电量低：菜单栏下方弹卡片 +（允许通知时）系统通知中心提醒充电
- (void)handleLowBatteryAlert:(MGBluetoothDevice *)device detail:(NSString *)detail pct:(int)pct {
    NSString *name = device.name.length ? device.name : @"蓝牙设备";
    NSString *bid = [NSBundle mainBundle].bundleIdentifier;
    NSString *exe = [[NSBundle mainBundle] executablePath] ?: @"";
    __weak typeof(self) weakSelf = self;
    if (bid.length && [exe containsString:@".app/"]) {
        NSString *ident = [NSString stringWithFormat:@"mg-battery-%@-%.0f",
                           device.address.length ? device.address : name,
                           [NSDate timeIntervalSinceReferenceDate]];
        [self postSystemNotificationWithTitle:[NSString stringWithFormat:@"%@ 电量低", name]
                                         body:detail
                                   identifier:ident];
    }
    [_toast showWithTitle:@"蓝牙设备电量低"
                    badge:nil
                rightText:[NSString stringWithFormat:@"%d%%", pct]
                 headline:name
                   detail:detail
                 footnote:nil
                     hint:@"点一下打开 I/O 页 · 10 秒后自动收起"
                    width:300 height:92 duration:10
                     tone:(pct <= 10 ? MGToastToneDanger : MGToastToneWarning)
               anchorView:_statusItem.button
                   onOpen:^{ [weakSelf openIOPage:nil]; }];
}

/// 反向供电：状态从「无」变为「有」时立即做三件事——写历史事件表、落一条告警、弹非激活通知卡。
/// 同一组端口持续反向供电期间不重复刷屏；恢复后再次出现会重新记录与提醒。
- (void)evaluateReversePowerWithSnapshot:(MGSnapshot *)snapshot {
    MGPowerSourceInfo *ps = snapshot.powerSource;
    if (!ps.available) return;   // 没读到端口角色时保持上一次状态，不误判恢复

    NSString *sig = ps.reversePowerActive ? ps.reverseSignature : @"";
    if (!_hasReverseState) {
        _hasReverseState = YES;
        _prevReverseSignature = @"";
    }
    if (sig.length == 0) {
        _prevReverseSignature = @"";
        return;
    }
    if ([sig isEqualToString:_prevReverseSignature]) return;   // 持续状态，不重复
    _prevReverseSignature = sig;

    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (MGPowerPortInfo *p in ps.reversePorts) [names addObject:p.name];
    NSString *portText = [names componentsJoinedByString:@"、"];
    NSString *detail = [NSString stringWithFormat:@"%@ 处于 Source 角色并检测到外部连接，请检查外设与线缆",
                        portText];

    // 1) 立即落盘到历史库 power_events（schema v2），同步写保证「先记录」
    [_history recordPowerEventKind:@"reverse_power" signature:sig detail:detail];
    // 2) 同时落一条告警（历史页告警列表 + 今日条数 + 可选系统通知）
    [_alerts emitExternalRule:MGAlertRuleReversePower detail:detail];
    // 3) 非激活弹窗：不管面板是否打开都弹，点击打开电路页
    __weak typeof(self) weakSelf = self;
    [_toast showWithTitle:@"检测到反向供电"
                    badge:@"已记录"
                rightText:@"查看电路 ›"
                 headline:nil
                   detail:detail
                 footnote:@"已立即写入历史库 · 告警记录 · 菜单栏亮红点"
                     hint:@"点一下打开电路页 · 12 秒后自动收起"
                    width:316 height:116 duration:12
                     tone:MGToastToneDanger
               anchorView:_statusItem.button
                   onOpen:^{ [weakSelf openCircuitPage:nil]; }];
    [self postSystemNotificationWithTitle:@"检测到反向供电"
                                     body:detail ?: @"端口出现反向供电，已记录"
                               identifier:[NSString stringWithFormat:@"mg-reverse-power-%.0f",
                                           [NSDate timeIntervalSinceReferenceDate]]];
    NSLog(@"[MG] 反向供电：%@", detail);
}

/// 统一系统通知入口：低电量与反向供电共用，自动跳过非 .app 环境（避免 CLI 自检弹通知）
- (void)postSystemNotificationWithTitle:(NSString *)title
                                   body:(NSString *)body
                             identifier:(NSString *)identifier {
    NSString *bid = [NSBundle mainBundle].bundleIdentifier;
    NSString *exe = [[NSBundle mainBundle] executablePath] ?: @"";
    if (!bid.length || ![exe containsString:@".app/"]) return;

    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    content.title = title ?: @"MonitorGent";
    content.body = body ?: @"";
    content.sound = [UNNotificationSound defaultSound];
    UNNotificationRequest *req = [UNNotificationRequest requestWithIdentifier:identifier
                                                                     content:content trigger:nil];
    UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
    [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound)
                          completionHandler:^(BOOL granted, NSError *error) {
        if (!granted) return;
        [center addNotificationRequest:req withCompletionHandler:^(NSError *err) {
            if (err) NSLog(@"[MG] 系统通知投递失败：%@", err.localizedDescription);
        }];
    }];
}

/// 后台异常耗电弹窗：把打分摘要整理成统一弹窗参数
- (void)showAnomalyToastWithSummary:(NSDictionary *)summary
                          anchorView:(NSView *)anchor
                              onOpen:(void (^)(void))onOpen {
    NSString *name = summary[@"name"] ?: @"未知进程";
    double score = [summary[@"score"] doubleValue];
    double ratio = [summary[@"ratio"] doubleValue];
    NSString *headline = ratio > 0
        ? [NSString stringWithFormat:@"%@ · 能耗 %.1f× 自身基线", name, ratio]
        : name;
    NSString *reason = summary[@"reason"] ?: @"";
    // 旧摘要把能耗倍数也拼在 reason 开头；弹窗第二行已经单独展示，去掉这段避免重复
    NSRange sep = [reason rangeOfString:@" · "];
    if (ratio > 0 && [reason hasPrefix:@"能耗"] && sep.location != NSNotFound) {
        reason = [reason substringFromIndex:sep.location + 3];
    }
    [_toast showWithTitle:@"后台异常耗电"
                    badge:nil
                rightText:[NSString stringWithFormat:@"异常分 %.0f", score]
                 headline:headline
                   detail:reason
                 footnote:nil
                     hint:@"点一下看详情 · 10 秒后自动收起"
                    width:300 height:92 duration:10
                     tone:(score >= 85 ? MGToastToneDanger : MGToastToneWarning)
               anchorView:anchor
                   onOpen:onOpen];
}

- (void)openCircuitPage:(id)sender {
    _panelView.page = MGPageCircuit;
    if (![self isPanelShown]) {
        [self togglePopover];
    } else {
        [self resizePanelToFit];
    }
}

- (void)openHistoryPage:(id)sender {
    _panelView.page = MGPageHistory;
    _historyFetchedAt = 0;
    if (![self isPanelShown]) {
        [self togglePopover];
    } else {
        [self prefetchHistoryIfNeeded];
        [self resizePanelToFit];
    }
}

- (void)toggleAlertRecord:(NSMenuItem *)sender {
    _alerts.recordEnabled = !_alerts.recordEnabled;
}

- (void)toggleAlertNotify:(NSMenuItem *)sender {
    _alerts.notifyEnabled = !_alerts.notifyEnabled;
}

- (void)sendTestNotification:(id)sender {
    [_alerts sendTestNotification];
}

- (void)openHistoryFolder:(id)sender {
    NSString *dir = [_history.databasePath stringByDeletingLastPathComponent];
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:dir]];
}

- (void)copyHistoryCSV:(id)sender {
    // 导出成临时 CSV 再读回字符串：避免再写一套「只拼字符串不落盘」的分支
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"mg-history-copy.csv"];
    NSError *err = nil;
    if (![_history exportToPath:tmp json:NO error:&err]) {
        NSLog(@"[MG] 复制历史 CSV 失败：%@", err.localizedDescription ?: @"未知错误");
        NSBeep();
        return;
    }
    NSString *csv = [NSString stringWithContentsOfFile:tmp encoding:NSUTF8StringEncoding error:NULL];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    if (!csv.length) {
        NSLog(@"[MG] 复制历史 CSV：导出为空，库里还没有样本");
        NSBeep();
        return;
    }
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb setString:csv forType:NSPasteboardTypeString];
    NSInteger lines = [[csv componentsSeparatedByString:@"\n"] count] - 1;
    NSLog(@"[MG] 已复制历史 CSV 到剪贴板：%ld 行", (long)lines);
}

- (void)clearAlertEvents:(id)sender {
    [_alerts clearEvents];
    _panelView.alertEvents = @[];
    if ([self isPanelShown]) [self resizePanelToFit];
}

- (void)revealInFinder:(id)sender {
    [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[NSBundle.mainBundle.bundleURL]];
}

- (void)quit:(id)sender {
    [NSApp terminate:nil];
}

#pragma mark - 开机自启

/// 优先用 macOS 13+ 的 SMAppService（在系统设置里可见、可关）；
/// 本机是自签证书，注册可能失败或落到「需要批准」，那就退回 LaunchAgent 保证真能自启。
- (BOOL)autostartEnabled {
    if (@available(macOS 13.0, *)) {
        if (SMAppService.mainAppService.status == SMAppServiceStatusEnabled) return YES;
    }
    return [[NSFileManager defaultManager] fileExistsAtPath:[self legacyLaunchAgentPath]];
}

- (void)toggleAutostart:(id)sender {
    [self setAutostartEnabled:![self autostartEnabled]];
}

- (void)setAutostartEnabled:(BOOL)on {
    if (@available(macOS 13.0, *)) {
        NSError *err = nil;
        BOOL ok = on ? [SMAppService.mainAppService registerAndReturnError:&err]
                     : [SMAppService.mainAppService unregisterAndReturnError:&err];
        // 注册「成功」但状态不是 Enabled（比如 RequiresApproval）时不能算数：
        // 那样用户还得去系统设置里手动批准，谈不上"开机自启"。
        if (ok && (!on || SMAppService.mainAppService.status == SMAppServiceStatusEnabled)) {
            [self removeLegacyLaunchAgent];   // 防止两套机制叠加、双重启动
            NSLog(@"[MG] 自启已通过 SMAppService 设为 %@", on ? @"开" : @"关");
            return;
        }
        NSLog(@"[MG] SMAppService %@ 未生效：%@ → 退回 LaunchAgent",
              on ? @"注册" : @"注销", err.localizedDescription ?: @"状态非 Enabled");
    }
    [self setLegacyLaunchAgentEnabled:on];
}

#pragma mark - LaunchAgent 兜底

- (NSString *)legacyLaunchAgentPath {
    return [NSHomeDirectory() stringByAppendingPathComponent:
            @"Library/LaunchAgents/com.wilkins.monitorgent.plist"];
}

- (void)removeLegacyLaunchAgent {
    NSString *path = [self legacyLaunchAgentPath];
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:path]) return;
    [self runLaunchctl:@[@"bootout", [NSString stringWithFormat:@"gui/%u", (unsigned)getuid()], path]];
    [fm removeItemAtPath:path error:NULL];
}

- (void)setLegacyLaunchAgentEnabled:(BOOL)on {
    NSString *path = [self legacyLaunchAgentPath];
    NSFileManager *fm = [NSFileManager defaultManager];

    if (!on) {
        [self removeLegacyLaunchAgent];
        return;
    }
    if ([fm fileExistsAtPath:path]) return;

    NSString *bundle = NSBundle.mainBundle.bundlePath;
    if (!bundle) return;

    // 用 open -a 而不是直接跑二进制：保证走 bundle 的 LSUIElement 配置
    NSDictionary *plist = @{
        @"Label": @"com.wilkins.monitorgent",
        @"ProgramArguments": @[@"/usr/bin/open", @"-a", bundle],
        @"RunAtLoad": @YES,
        @"KeepAlive": @NO,
        @"ProcessType": @"Interactive",
    };
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:plist
                                                              format:NSPropertyListXMLFormat_v1_0
                                                             options:0
                                                               error:NULL];
    if (!data) return;

    NSString *dir = [path stringByDeletingLastPathComponent];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
    if (![data writeToFile:path atomically:YES]) return;

    [self runLaunchctl:@[@"bootstrap", [NSString stringWithFormat:@"gui/%u", (unsigned)getuid()], path]];
    NSLog(@"[MG] 自启已通过 LaunchAgent 设为开：%@", path);
}

- (void)runLaunchctl:(NSArray<NSString *> *)args {
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/launchctl"];
    task.arguments = args;
    task.standardOutput = [NSFileHandle fileHandleWithNullDevice];
    task.standardError = [NSFileHandle fileHandleWithNullDevice];
    @try {
        [task launchAndReturnError:NULL];
        [task waitUntilExit];
    } @catch (NSException *e) {
        // launchctl 失败不影响主流程，文件已写入即可在下次登录生效
    }
}

@end
