//
//  MGPanelView.m
//  MonitorGent
//
//  面板是手绘布局：一条自顶向下的游标走完，draw = NO 时只算高度。
//  五页：概览（功率/温度/CPU）、内存（环+分段+分页+进程）、电池、I/O（网络/磁盘）、传感器。
//  每张卡的高度在块首用常量算出，卡片底色必须先画，再画内容。
//

#import "MGPanelViewInternal.h"
#import "MGFanControl.h"
#include <math.h>

NSArray<NSNumber *> *MGAllPages(void) {
    static NSArray *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *m = [NSMutableArray array];
        for (int i = 0; i < MGPageCount; i++) [m addObject:@(i)];
        all = [m copy];
    });
    return all;
}

NSString *MGPageTitle(MGPage page) {
    switch (page) {
        case MGPageOverview: return @"概览";
        case MGPageMemory:   return @"内存";
        case MGPageBattery:  return @"电池";
        case MGPageIO:       return @"I/O";
        case MGPageSensors:  return @"传感器";
        case MGPageHistory:  return @"历史";
        case MGPageFan:      return @"风扇";
        case MGPageCircuit:  return @"电路";
        case MGPagePorts:    return @"接口";
        default:             return @"";
    }
}

NSArray<NSNumber *> *MGDefaultPagesForFanCount(int fanCount) {
    // 无论有没有风扇，「风扇」页都保留：无风扇机型在页内明确告知「本机无风扇」
    (void)fanCount;
    return MGAllPages();
}

@implementation MGPanelView

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _powerHistory = @[];
        _tempHistory = @[];
        _fanHistory = @[];
        _memoryHistory = @[];
        _cpuUserHistory = @[];
        _cpuSystemHistory = @[];
        _netDownHistory = @[];
        _netUpHistory = @[];
        _diskReadHistory = @[];
        _diskWriteHistory = @[];
        _refreshText = @"1.0s";
        _fanMode = 0;
        _fanManualPercent = 50.0;
        _fanDragPointIndex = -1;
        _fanExecutorAvailable = NO;
        _fanInstalling = NO;
        _fanControlNote = @"";
        _page = MGPageOverview;
        _visiblePages = MGDefaultPagesForFanCount(0);
        _eased = [NSMutableDictionary dictionary];
        _cardRects = [NSMutableDictionary dictionary];
        _cardTints = [NSMutableDictionary dictionary];
        _hoverDetailT = 0;
        _reveal = 1;
        _pageReveal = 1;
        _hoverTab = -1;
        _hasMouse = NO;
        _scrollPhase = 1;
        _pillReady = NO;
        _pillRow = -1;
        _alertTargetPage = -1;
        _heroT = 1;
        _refreshInterval = 1.0;
        _maxHeight = 0;
        _tempRowLimit = 20;
        _cpuRowLimit = 6;
        _glassEnabled = YES;
        _customBorderAlpha = 0;
        _customHeaderWashAlpha = 0;
        self.wantsLayer = YES;
    }
    return self;
}

- (BOOL)isFlipped { return YES; }

#pragma mark - 可见页

/// 实际要画的页（已按 MGPage 顺序排好）。用户把某一页关掉后，页签会自动重新平分宽度。
- (NSArray<NSNumber *> *)orderedVisiblePages {
    if (!_visiblePages.count) return MGAllPages();
    return _visiblePages;
}

- (void)setVisiblePages:(NSArray<NSNumber *> *)visiblePages {
    NSMutableArray *norm = [NSMutableArray array];
    for (int i = 0; i < MGPageCount; i++) {
        if ([visiblePages containsObject:@(i)]) [norm addObject:@(i)];
    }
    if (!norm.count) [norm addObject:@(MGPageOverview)];   // 至少留一页

    BOOL same = (norm.count == _visiblePages.count);
    if (same) {
        for (NSUInteger i = 0; i < norm.count; i++) {
            if (![norm[i] isEqual:_visiblePages[i]]) { same = NO; break; }
        }
    }
    if (same) return;

    _visiblePages = [norm copy];

    // 当前页被关掉了就跳到最近的可见页（优先往后找，找不到取第一页）
    if (![norm containsObject:@(_page)]) {
        MGPage next = (MGPage)[norm.firstObject intValue];
        for (NSNumber *n in norm) {
            if (n.integerValue > _page) { next = (MGPage)n.integerValue; break; }
        }
        _page = next;
        _pillReady = NO;
    }

    for (int i = 0; i < MGPageCount; i++) _tabRects[i] = NSZeroRect;
    [_cardRects removeAllObjects];
    _hoverCardKey = nil;
    _hoverDetailT = 0;
    [self setNeedsDisplay:YES];
    if (self.onLayoutChanged) self.onLayoutChanged();
}

+ (CGFloat)panelWidth { return kMGWidth; }

- (NSSize)fittingSizeForSnapshot:(MGSnapshot *)snapshot {
    _tempRowLimit = 20;
    _cpuRowLimit = 6;
    CGFloat h = [self layoutPanel:CGRectMake(0, 0, kMGWidth, 0) snapshot:snapshot draw:NO];
    // 面板太高时 AppKit 会把 popover 整体上移，顶部页签被菜单栏吃掉。
    // 先压缩「逐点温度」行数，再压缩「CPU 占用排行」行数，直到能放进屏幕可见区；页签永远留在最上面。
    if (self.maxHeight > 0) {
        while (h > self.maxHeight) {
            if (_tempRowLimit > 4) {
                _tempRowLimit -= 2;
            } else if (_cpuRowLimit > 1) {
                _cpuRowLimit -= 1;
            } else {
                break;
            }
            h = [self layoutPanel:CGRectMake(0, 0, kMGWidth, 0) snapshot:snapshot draw:NO];
        }
    }
    return NSMakeSize(kMGWidth, h);
}

- (void)setSnapshot:(MGSnapshot *)snapshot {
    _snapshot = snapshot;

    if (snapshot && !isnan(snapshot.power.wallW)) {
        double v = snapshot.power.wallW;
        if (!_heroReady) {
            _heroPrev = v;
            _heroCur = v;
            _heroT = 1;
            _heroReady = YES;
        } else if (fabs(v - _heroCur) > 0.02) {
            _heroPrev = _heroCur;
            _heroCur = v;
            _heroT = 0;
        }
    }
    [self wakeAnimDriver];
    [self setNeedsDisplay:YES];
}

- (void)setAlertBadge:(NSInteger)alertBadge {
    if (_alertBadge == alertBadge) return;
    _alertBadge = alertBadge;
    [self setNeedsDisplay:YES];
}
- (void)setAlertText:(NSString *)alertText {
    NSString *t = [alertText copy] ?: @"";
    if ([_alertText isEqualToString:t]) return;
    _alertText = t;
    [self setNeedsDisplay:YES];
}

- (void)setPowerHistory:(NSArray<NSNumber *> *)v     { _powerHistory = [v copy];      [self setNeedsDisplay:YES]; }
- (void)setTempHistory:(NSArray<NSNumber *> *)v      { _tempHistory = [v copy];       [self setNeedsDisplay:YES]; }
- (void)setMemoryHistory:(NSArray<NSNumber *> *)v    { _memoryHistory = [v copy];     [self setNeedsDisplay:YES]; }
- (void)setCpuUserHistory:(NSArray<NSNumber *> *)v    { _cpuUserHistory = [v copy];    [self setNeedsDisplay:YES]; }
- (void)setCpuSystemHistory:(NSArray<NSNumber *> *)v  { _cpuSystemHistory = [v copy];  [self setNeedsDisplay:YES]; }
- (void)setNetDownHistory:(NSArray<NSNumber *> *)v   { _netDownHistory = [v copy];    [self setNeedsDisplay:YES]; }
- (void)setNetUpHistory:(NSArray<NSNumber *> *)v     { _netUpHistory = [v copy];      [self setNeedsDisplay:YES]; }
- (void)setDiskReadHistory:(NSArray<NSNumber *> *)v  { _diskReadHistory = [v copy];   [self setNeedsDisplay:YES]; }
- (void)setDiskWriteHistory:(NSArray<NSNumber *> *)v { _diskWriteHistory = [v copy];  [self setNeedsDisplay:YES]; }

- (void)drawRect:(NSRect)dirtyRect {
    if (_customPanelFill || _customBorderAlpha > 0) {
        // 轻墨托底 / 卡片托底 / 轻雾玻璃：自定义底色（轻雾玻璃交给下层 NSVisualEffectView 模糊），
        // 再补一圈 1 px 圆角描边。离屏渲染时给 backdrop 仅用于预览核对。
        if (_renderBackdrop) {
            [_renderBackdrop setFill];
            NSRectFill(self.bounds);
        }
        if (_customPanelFill) {
            [_customPanelFill setFill];
            NSRectFill(self.bounds);
        }
        if (_customHeaderWashAlpha > 0) {
            NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:self.bounds
                                                                  xRadius:kMGRadius
                                                                  yRadius:kMGRadius];
            [NSGraphicsContext saveGraphicsState];
            [clip addClip];
            [[NSColor colorWithSRGBRed:6.0/255.0 green:8.0/255.0 blue:12.0/255.0
                                 alpha:_customHeaderWashAlpha] setFill];
            NSRectFill(NSMakeRect(0, 0, self.bounds.size.width, 108));
            [NSGraphicsContext restoreGraphicsState];
        }
        if (_customBorderAlpha > 0) {
            NSRect borderRect = NSInsetRect(self.bounds, 0.5, 0.5);
            NSBezierPath *border = [NSBezierPath bezierPathWithRoundedRect:borderRect
                                                                   xRadius:kMGRadius
                                                                   yRadius:kMGRadius];
            [[NSColor colorWithWhite:1.0 alpha:_customBorderAlpha] setStroke];
            border.lineWidth = 1.0;
            [border stroke];
        }
    } else if (_glassEnabled) {
        // 玻璃：底色交给 NSPopover 的毛玻璃材质，这里叠一整层液态玻璃光效。
        // 离屏预览没有真实毛玻璃，用 renderBackdrop 铺一层与 solid 同款的不透明渐变，
        // 保证底色正确（直接 setFill + NSRectFill 在翻转离屏上下文里不生效）。
        if (_renderBackdrop) {
            static NSGradient *fakeDark, *fakeLight;
            static dispatch_once_t fakeOnce;
            dispatch_once(&fakeOnce, ^{
                fakeDark = [[NSGradient alloc] initWithStartingColor:
                            [NSColor colorWithSRGBRed:0.16 green:0.16 blue:0.19 alpha:1.0]
                                                        endingColor:
                            [NSColor colorWithSRGBRed:0.22 green:0.22 blue:0.26 alpha:1.0]];
                fakeLight = [[NSGradient alloc] initWithStartingColor:
                             [NSColor colorWithSRGBRed:0.94 green:0.94 blue:0.97 alpha:1.0]
                                                          endingColor:
                             [NSColor colorWithSRGBRed:0.90 green:0.90 blue:0.94 alpha:1.0]];
            });
            NSColor *rgb = [_renderBackdrop colorUsingColorSpace:NSColorSpace.deviceRGBColorSpace];
            BOOL d = (rgb.redComponent * 0.299 + rgb.greenComponent * 0.587
                      + rgb.blueComponent * 0.114) < 0.5;
            [(d ? fakeDark : fakeLight) drawInRect:self.bounds angle:-90];
        }

        BOOL dark = NO;
        if (_renderBackdrop) {
            // 离屏：按假底亮度推断，避免白色高光叠在深色底上变成一片白
            NSColor *rgb = [_renderBackdrop colorUsingColorSpace:NSColorSpace.deviceRGBColorSpace];
            CGFloat lum = rgb.redComponent * 0.299 + rgb.greenComponent * 0.587
                        + rgb.blueComponent * 0.114;
            dark = lum < 0.5;
        } else {
            NSString *match = [self.effectiveAppearance bestMatchFromAppearancesWithNames:
                               @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
            dark = [match isEqualToString:NSAppearanceNameDarkAqua];
        }
        MGDrawLiquidGlass(self.bounds, _specPoint, _hasMouse, _pulse, dark);
    } else {
        // 实心：铺不透明底色。深色走接近纯黑（卡片 #1C1C1E 才能立起来），
        // 浅色走系统 grouped 背景。不用半透明材质，避免壁纸亮部透上来形成脏斑。
        static NSColor *top, *bottom;
        static NSGradient *bg;
        static dispatch_once_t bgOnce;
        dispatch_once(&bgOnce, ^{
            top = [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *a) {
                BOOL dark = [[a bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]]
                             isEqualToString:NSAppearanceNameDarkAqua];
                return dark ? [NSColor colorWithSRGBRed:0.070 green:0.070 blue:0.075 alpha:1.0]
                            : [NSColor colorWithSRGBRed:0.949 green:0.949 blue:0.961 alpha:1.0];
            }];
            bottom = [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *a) {
                BOOL dark = [[a bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]]
                             isEqualToString:NSAppearanceNameDarkAqua];
                return dark ? [NSColor colorWithSRGBRed:0.043 green:0.043 blue:0.047 alpha:1.0]
                            : [NSColor colorWithSRGBRed:0.929 green:0.929 blue:0.945 alpha:1.0];
            }];
            bg = [[NSGradient alloc] initWithStartingColor:top endingColor:bottom];
        });
        [bg drawInRect:self.bounds angle:-90];
    }

    MGSnapshot *eased = [self easedSnapshot];
    // 缓出曲线：开头快、收尾稳，比线性更有质感
    CGFloat rv = 1 - powf(1 - _reveal, 3);
    CGFloat pv = 1 - powf(1 - _pageReveal, 3);
    CGFloat alpha = _animating ? (rv * pv) : 1.0;
    CGFloat dy = _animating ? ((1 - rv) * 9 + (1 - pv) * 7) : 0;


    CGContextRef ctx = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(ctx);
    CGContextSetAlpha(ctx, MAX(0.02, alpha));
    if (fabs(dy) > 0.01) CGContextTranslateCTM(ctx, 0, dy);

    gMGRingSweep = _animating ? pv : 1.0;
    // 诊断用：离屏渲染时可用 MG_RENDER_PULSE / MG_RENDER_SCROLL 固定相位，
    // 便于把「随脉冲变化」的像素与「随数据变化」的像素区分开。
    const char *dbgPulse = getenv("MG_RENDER_PULSE");
    gMGPulse = dbgPulse ? atof(dbgPulse) : (_animating ? _pulse : 1.0);
    gMGScrollPhase = 1.0;   // 趋势图不再滚动（滚动会在玻璃面板上产生闪烁）
    [self layoutPanel:self.bounds snapshot:eased draw:YES];
    gMGRingSweep = 1.0;
    gMGScrollPhase = 1.0;

    CGContextRestoreGState(ctx);
}

#pragma mark - 动效

/// 指数缓动：每帧向目标靠拢 k，差值足够小时直接吸附，避免永远逼近。
/// 吸附阈值放宽到 0.4%（下限 0.02）：一个刷新周期内必定停稳，
/// 不再每帧追着采样噪声微动（否则功率分流图会持续抖动、看着发晕）。
static double MGEaseTo(NSMutableDictionary *store, NSString *key, double target, double k,
                       BOOL *moving) {
    if (isnan(target)) return target;
    NSNumber *cur = store[key];
    if (!cur) { store[key] = @(target); return target; }
    double v = cur.doubleValue;
    double next = v + (target - v) * k;
    double eps = MAX(0.02, fabs(target) * 0.004);
    if (fabs(target - next) < eps) next = target;
    store[key] = @(next);
    if (next != target) *moving = YES;
    return next;
}

#define MG_EASE(field, expr) MGEaseTo(_eased, field, (expr), 0.22, &_easeMoving)

/// 把数值缓动后的副本交给绘制，避免每处 layout 都写一遍插值
- (MGSnapshot *)easedSnapshot {
    MGSnapshot *src = _snapshot;
    if (!src || !_animating) return src;
    _easeMoving = NO;

    MGSnapshot *d = [[MGSnapshot alloc] init];
    d.chipName = src.chipName;
    d.hasBattery = src.hasBattery;
    d.coreUsage = src.coreUsage;
    d.coreUser = src.coreUser;
    d.coreSystem = src.coreSystem;
    d.topProcesses = src.topProcesses;
    d.topCPUProcesses = src.topCPUProcesses;
    d.volumes = src.volumes;
    d.bluetoothState = src.bluetoothState;
    d.bluetoothDevices = src.bluetoothDevices;
    d.bluetoothPairedCount = src.bluetoothPairedCount;
    d.tempReadings = src.tempReadings;
    d.tempStats = src.tempStats;
    d.osVersion = src.osVersion;
    d.uptimeSeconds = src.uptimeSeconds;
    d.load1 = src.load1;
    d.load5 = src.load5;
    d.load15 = src.load15;
    d.processCount = src.processCount;
    d.kernelVersion = src.kernelVersion;
    d.modelIdentifier = src.modelIdentifier;
    d.adapterWatts = src.adapterWatts;
    d.adapterMaxWatts = src.adapterMaxWatts;
    d.adapterDesc = src.adapterDesc;
    d.batterySerial = src.batterySerial;
    d.lowPowerMode = src.lowPowerMode;
    // 电路 / 接口两页的整套数据必须原样带过来，否则开面板做缓动动画时
    // 页面拿到的是没有 powerSource / interfaces 的副本，会一直显示「等待数据」。
    d.powerSource = src.powerSource;
    d.interfaces = src.interfaces;
    d.topEnergyProcesses = src.topEnergyProcesses;
    d.busiestProcess = src.busiestProcess;
    d.timestamp = src.timestamp;
    d.publicIP = src.publicIP;
    d.publicIPCountry = src.publicIPCountry;
    d.wifiSSID = src.wifiSSID;
    d.localIP = src.localIP;
    d.pingLoss = src.pingLoss;
    d.gpuCoreCount = src.gpuCoreCount;
    d.displayHz = src.displayHz;
    d.diskTotal = src.diskTotal;
    d.diskFree = src.diskFree;
    d.gpuMemUsed = src.gpuMemUsed;
    d.gpuMemAllocated = src.gpuMemAllocated;

    MGPower p = src.power;
    p.wallW       = MG_EASE(@"wallW", p.wallW);
    p.systemLoadW = MG_EASE(@"systemLoad", p.systemLoadW);
    p.batteryW    = MG_EASE(@"batteryW", p.batteryW);
    p.cpuW        = MG_EASE(@"cpuW", p.cpuW);
    p.gpuW        = MG_EASE(@"gpuW", p.gpuW);
    p.aneW        = MG_EASE(@"aneW", p.aneW);
    p.dramW       = MG_EASE(@"dramW", p.dramW);
    p.socW        = MG_EASE(@"socW", p.socW);
    p.adapterV    = MG_EASE(@"adapterV", p.adapterV);
    p.adapterA    = MG_EASE(@"adapterA", p.adapterA);
    d.power = p;

    MGTemps t = src.temps;
    t.cpuP     = MG_EASE(@"tempP", t.cpuP);
    t.cpuE     = MG_EASE(@"tempE", t.cpuE);
    t.gpu      = MG_EASE(@"tempG", t.gpu);
    t.battery  = MG_EASE(@"tempB", t.battery);
    t.ssd      = MG_EASE(@"tempS", t.ssd);
    t.memoryIO = MG_EASE(@"tempM", t.memoryIO);
    d.temps = t;

    MGMemory m = src.memory;
    if (m.total > 0) {
        double used = MG_EASE(@"memUsed", (double)m.used);
        m.used = (uint64_t)MAX(0.0, used);
        m.available = m.total > m.used ? m.total - m.used : 0;
    }
    m.pressurePct = MG_EASE(@"memPressure", m.pressurePct);
    d.memory = m;

    MGBattery b = src.battery;
    b.percent      = (int)lround(MG_EASE(@"battPct", (double)b.percent));
    b.temperatureC = MG_EASE(@"battTemp", b.temperatureC);
    b.healthPercent = MG_EASE(@"battHealth", b.healthPercent);
    b.watts        = MG_EASE(@"battW", b.watts);
    b.voltage      = MG_EASE(@"battV", b.voltage);
    d.battery = b;

    MGCPULoad c = src.cpu;
    c.total  = MG_EASE(@"cpuTotal", c.total);
    c.user   = MG_EASE(@"cpuUser", c.user);
    c.system = MG_EASE(@"cpuSystem", c.system);
    d.cpu = c;

    d.gpuUtil = MG_EASE(@"gpuUtil", src.gpuUtil);
    d.cpuFreqPMHz = MG_EASE(@"freqP", src.cpuFreqPMHz);
    d.cpuFreqEMHz = MG_EASE(@"freqE", src.cpuFreqEMHz);
    d.cpuFreqPMaxMHz = src.cpuFreqPMaxMHz;
    d.cpuFreqEMaxMHz = src.cpuFreqEMaxMHz;

    MGNetIO n = src.net;
    n.downBps = MG_EASE(@"netDown", n.downBps);
    n.upBps   = MG_EASE(@"netUp", n.upBps);
    d.net = n;

    MGDiskIO k = src.disk;
    k.readBps  = MG_EASE(@"diskRead", k.readBps);
    k.writeBps = MG_EASE(@"diskWrite", k.writeBps);
    d.disk = k;

    d.paging = src.paging;
    d.pingMs = MG_EASE(@"ping", src.pingMs);
    d.fans = src.fans;   // 风扇页：风扇读数不缓动（转速本身由系统平滑），必须原样带过来
    return d;
}

- (void)setAnimating:(BOOL)animating {
    if (getenv("MG_DEBUG_ANIM")) fprintf(stderr, "[anim] setAnimating %d\n", (int)animating);
    _animating = animating;
    if (animating) {
        _reveal = 0;
        _pageReveal = 1;
        _lastTick = 0;
        _lastActiveTick = 0;
        // 每次弹出都从「没有悬停」开始：上一次关窗时鼠标可能停在某张卡上，
        // 不清理的话重开面板会看到一张凭空展开的卡。
        BOOL hadHover = (_hoverCardKey != nil);
        _hoverCardKey = nil;
        _hoverDetailT = 0;
        [_eased removeAllObjects];   // 首帧直接对齐真实值，只做淡入不做数字滚动
        _easeMoving = NO;
        [self startAnimDriver];
        if (hadHover && self.onLayoutChanged) self.onLayoutChanged();
    } else {
        [self stopAnimDriver];
        _lastActiveTick = 0;
        _reveal = 1;
        _pageReveal = 1;
        [self setNeedsDisplay:YES];
    }
}

/// 显示器真实刷新率。NSScreen.maximumFramesPerSecond 在部分场景返回 0，
/// 所以以主显示器的实际显示模式为准。
static NSInteger MGMaxFPS(void) {
    CGDirectDisplayID did = CGMainDisplayID();
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(did);
    if (mode) {
        double hz = CGDisplayModeGetRefreshRate(mode);
        CFRelease(mode);
        if (hz > 30) return (NSInteger)lround(hz);
    }
    NSInteger f = (NSInteger)NSScreen.mainScreen.maximumFramesPerSecond;
    return f > 30 ? f : 60;
}

/// 动画驱动：优先 CADisplayLink（跟着屏幕刷新走，不会像 NSTimer 那样抖），
/// 老系统退回 60fps 定时器。
- (void)startAnimDriver {
    if (_displayLink || _animTimer) return;
    _lastTick = 0;   // 空闲停表后重新起步，首帧按 1/60s 计，避免动画跳一下
    _lastActiveTick = CACurrentMediaTime();

    if (@available(macOS 14.0, *)) {
        if ([self respondsToSelector:@selector(displayLinkWithTarget:selector:)]) {
            CADisplayLink *link = [self displayLinkWithTarget:self selector:@selector(displayLinkFired:)];
            // 上限跟着显示器来：120Hz 屏就跑到 120，但常驻动效只给 60
            NSInteger maxFPS = MGMaxFPS();
            link.preferredFrameRateRange = CAFrameRateRangeMake(30, (float)maxFPS, (float)maxFPS);
            [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
            _displayLink = link;
            return;
        }
    }

    _animTimer = [NSTimer timerWithTimeInterval:1.0 / 60.0
                                         target:self
                                       selector:@selector(animTick)
                                       userInfo:nil
                                        repeats:YES];
    _animTimer.tolerance = 0.001;
    [NSRunLoop.mainRunLoop addTimer:_animTimer forMode:NSRunLoopCommonModes];
}

- (void)stopAnimDriver {
    if (_displayLink) {
        id link = _displayLink;
        [link invalidate];      // 用 id 发消息，避开 14.0 可用性标注
        _displayLink = nil;
    }
    if (_animTimer) {
        [_animTimer invalidate];
        _animTimer = nil;
    }
}

- (void)wakeAnimDriver {
    if (!_animating) return;
    [self startAnimDriver];
}

- (void)displayLinkFired:(id)sender {
    if (@available(macOS 14.0, *)) {
        CADisplayLink *link = (CADisplayLink *)sender;
        // 面板可见时跟满显示器刷新率，入场与常驻都不降帧
        NSInteger maxFPS = MGMaxFPS();
        float target = (float)maxFPS;   // 先测满帧是否稳，稳就一直跑满
        if (fabs(link.preferredFrameRateRange.maximum - target) > 0.5) {
            link.preferredFrameRateRange = CAFrameRateRangeMake(30, (float)maxFPS, target);
        }
    }
    [self animTick];
}

- (void)animTick {
    CFTimeInterval now = CACurrentMediaTime();
    CGFloat dt = (_lastTick > 0) ? (CGFloat)(now - _lastTick) : (CGFloat)(1.0 / 60.0);
    _lastTick = now;
    if (dt > 0.1) dt = 0.1;
    if (dt < 0.001) dt = 0.001;

    BOOL entering = (_reveal < 1 || _pageReveal < 1 || _heroT < 1 || fabs(_slideDir) > 0);

    // 趋势图不再逐帧滚动（见 MGDrawSparklineScaled 注释）

    // 页签指示器：弹簧带一点过冲，切页更有手感
    if (_pillReady) {
        CGFloat target = _tabRects[_page].origin.x + 3;
        CGFloat k = 520, damp = 30;
        _pillV += (target - _pillX) * k * dt - _pillV * damp * dt;
        _pillX += _pillV * dt;
        if (fabs(target - _pillX) < 0.15 && fabs(_pillV) < 1.5) {
            _pillX = target;
            _pillV = 0;
        }
    }

    if (_hasMouse) {
        _specPoint.x += (_mousePoint.x - _specPoint.x) * MIN(1.0, dt * 12);
        _specPoint.y += (_mousePoint.y - _specPoint.y) * MIN(1.0, dt * 12);
    }

    if (_heroT < 1) _heroT = MIN(1, _heroT + dt / 0.26);
    // 悬停详情淡入（高度是瞬间变的，只有内容做淡入，避免 popover 逐帧改尺寸发抖）
    if (_hoverCardKey && _hoverDetailT < 1) {
        _hoverDetailT = MIN(1, _hoverDetailT + dt / 0.12);
        entering = YES;
    }
    if (_reveal < 1) _reveal = MIN(1, _reveal + dt / 0.42);
    if (_pageReveal < 1) _pageReveal = MIN(1, _pageReveal + dt / 0.22);
    _pulse = fmodf(_pulse + (CGFloat)(dt / 1.4), 1.0f);

    // 风扇叶片：按各自 RPM 推进角度（rpm × 0.20 度/秒，与 mockups/fan-panel-unlocked.html 同一套换算）。
    // 2480 RPM ≈ 1.4 圈/秒，6800 ≈ 3.8 圈/秒；风扇页可见时跑满刷新率，别让高速旋转被打成跳跃。
    if (_snapshot.fans.count > 0) {
        int n = MIN(_snapshot.fans.count, kMGMaxFans);
        for (int i = 0; i < n; i++) {
            double r = _snapshot.fans.fan[i].actualRPM;
            if (isnan(r) || r < 0) r = 0;
            _fanAngle[i] = (CGFloat)fmod(_fanAngle[i] + r * 0.20 * dt, 360.0);
        }
        if (_page == MGPageFan) entering = YES;
    }
    if (_pillReady && (_pillV != 0 || fabs(_pillX - (_tabRects[_page].origin.x + 3)) > 0.3)) entering = YES;

    static int dbgOn = -1;
    if (dbgOn < 0) dbgOn = (getenv("MG_DEBUG_ANIM") != NULL) ? 1 : 0;
    if (dbgOn) {
        static int dbg = 0;
        static double sumDt = 0, maxDt = 0;
        static int longFrames = 0;
        sumDt += dt; if (dt > maxDt) maxDt = dt;
        if (dt > 0.034) longFrames++;          // 超过 34ms 视为掉帧（低于 30fps）
        if (++dbg % 120 == 0) {
            fprintf(stderr, "[anim] 帧率≈%.0ffps  最大间隔%.1fms  掉帧%d/%d\n",
                    sumDt > 0 ? 120.0 / sumDt : 0, maxDt * 1000, longFrames, 120);
            sumDt = 0; maxDt = 0; longFrames = 0;
        }
    }

    // 数值缓动未收敛、或鼠标镜面高光还在跟随：继续出帧
    if (_easeMoving) entering = YES;
    if (_hasMouse &&
        (fabs(_mousePoint.x - _specPoint.x) > 0.05 || fabs(_mousePoint.y - _specPoint.y) > 0.05)) {
        entering = YES;
    }

    // 没有动画时不空转重绘：只在新样本 / 悬停 / 切页 / 风扇页旋转时出帧。
    // 连续 0.35 秒无动画就直接停掉 display link / timer，真正空闲时不再占 CPU 与唤醒。
    if (!entering) {
        if (_animating && now - _lastActiveTick > 0.35) {
            [self stopAnimDriver];
        }
        return;
    }
    _lastActiveTick = now;
    _idleTick = 0;
    [self setNeedsDisplay:YES];
}

#pragma mark - 悬停

#pragma mark 卡片悬停展开

/// 详情行高与间距。行数固定（每张卡自己定），所以展开高度是常量，
/// 布局两次（draw:NO/YES）结果一致，popover 尺寸不会抖。
static const CGFloat kMGDetailRowH = 17;
static const CGFloat kMGDetailPad  = 9;     // 分隔线以上的留白

- (BOOL)isCardHovered:(NSString *)key {
    return _hoverCardKey && [_hoverCardKey isEqualToString:key];
}

/// 悬停时要给卡片多加的高度；未悬停返回 0。rows = 详情单元格数（2 列排布）
- (CGFloat)hoverExtraForCard:(NSString *)key cells:(NSInteger)cells {
    if (cells <= 0 || ![self isCardHovered:key]) return 0;
    NSInteger lines = (cells + 1) / 2;
    return kMGDetailPad + lines * kMGDetailRowH;
}

/// 记下卡片真实矩形，mouseMoved 用它做命中测试
- (void)registerCard:(NSString *)key rect:(NSRect)rect tint:(NSColor *)tint {
    _cardRects[key] = [NSValue valueWithRect:rect];
    _cardTints[key] = tint;
}

/// 2 列 × N 行的详情表：左 label 灰、右 value 亮；上面一条细分隔线
- (void)drawDetailCells:(NSArray<NSArray *> *)cells
                 bottom:(CGFloat)bottom
                    x0:(CGFloat)x0
                 width:(CGFloat)w
                 alpha:(CGFloat)alpha {
    if (cells.count == 0 || alpha <= 0.01) return;
    NSInteger lines = (cells.count + 1) / 2;
    CGFloat top = bottom - lines * kMGDetailRowH;

    // 分隔线：给展开内容一个明确的起点，不然像卡片里凭空多了一行字
    NSColor *sep = [MGDivider() colorWithAlphaComponent:0.9 * alpha];
    [sep setFill];
    NSRectFill(NSMakeRect(x0, top - kMGDetailPad + 2, w, 1));

    CGFloat halfW = w / 2;
    NSColor *labelC = [MGTertiary() colorWithAlphaComponent:alpha];
    NSColor *valueC = [MGSecondary() colorWithAlphaComponent:alpha];
    const CGFloat labelW = 62;     // 标签独占的宽度，值再长也只会被截断，不会压到标签上
    for (NSUInteger i = 0; i < cells.count; i++) {
        NSArray *cell = cells[i];
        NSInteger col = (NSInteger)(i % 2), line = (NSInteger)(i / 2);
        CGFloat cx = x0 + halfW * col;
        CGFloat cy = top + line * kMGDetailRowH;
        CGFloat cellW = halfW - 12;
        MGDrawText(cell[0], NSMakeRect(cx, cy + 3, labelW, 12), 9.0, labelC,
                   NSFontWeightRegular, NSTextAlignmentLeft, NO);
        NSColor *vc = cell.count > 2 ? cell[2] : valueC;
        vc = [vc colorWithAlphaComponent:alpha];
        MGDrawText(cell[1], NSMakeRect(cx + labelW, cy + 1, cellW - labelW, 15), 10.5, vc,
                   NSFontWeightSemibold, NSTextAlignmentRight, YES);
    }
}

/// 悬停卡片描边：一圈 1.3pt 彩色细边 + 很淡的底色，模仿系统「焦点卡片」
static void MGDrawCardHoverRing(NSRect rect, NSColor *tint, CGFloat t) {
    if (t <= 0.01) return;
    NSRect r = NSInsetRect(rect, 0.6, 0.6);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r
                                                     xRadius:kMGRadius - 0.6
                                                      yRadius:kMGRadius - 0.6];
    [[tint colorWithAlphaComponent:0.06 * t] setFill];
    [p fill];
    // 描边对比度按「本色」很难统一：青色/橙色够亮，靛蓝在深色卡片上几乎看不见，
    // 所以统一提亮到 0.62 并且用 1.4pt，浅色主题下也不会过重。
    [[tint colorWithAlphaComponent:0.62 * t] setStroke];
    p.lineWidth = 1.4;
    [p stroke];
}

- (NSString *)cardKeyAtPoint:(NSPoint)p {
    for (NSString *key in _cardRects) {
        if (NSPointInRect(p, _cardRects[key].rectValue)) return key;
    }
    return nil;
}

/// 切换悬停卡片。卡片高度会变，必须通知宿主重设 popover 尺寸（一次性，不逐帧改）。
- (void)setHoverCardKey:(NSString *)key {
    if (key == _hoverCardKey || [key isEqualToString:_hoverCardKey ?: @""]) return;
    _hoverCardKey = [key copy];
    _hoverDetailT = 0;
    if (getenv("MG_DEBUG_HOVER")) {
        NSRect wf = self.window ? self.window.frame : NSZeroRect;
        fprintf(stderr, "[hover] %s  view=(%.0f,%.0f %.0fx%.0f) win=(%.0f,%.0f)\n",
                key ? key.UTF8String : "(none)", self.frame.origin.x, self.frame.origin.y,
                self.frame.size.width, self.frame.size.height, wf.origin.x, wf.origin.y);
    }
    if (key) [[NSCursor pointingHandCursor] set];
    else [[NSCursor arrowCursor] set];
    if (self.onLayoutChanged) self.onLayoutChanged();
    [self wakeAnimDriver];
    [self setNeedsDisplay:YES];
}

- (void)forceHoverCard:(NSString *)key {
    _hoverCardKey = [key copy];
    _hoverDetailT = 1;
    [self setNeedsDisplay:YES];
}

- (NSRect)cardRectForKey:(NSString *)key {
    NSValue *v = _cardRects[key];
    return v ? v.rectValue : NSZeroRect;
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:self.bounds
                                             options:(NSTrackingMouseMoved |
                                                      NSTrackingMouseEnteredAndExited |
                                                      NSTrackingActiveAlways |
                                                      NSTrackingInVisibleRect)
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    _mousePoint = p;
    if (!_hasMouse) { _specPoint = p; _hasMouse = YES; }
    NSInteger tab = -1;
    for (NSNumber *n in [self orderedVisiblePages]) {
        int i = n.intValue;
        if (NSPointInRect(p, _tabRects[i])) { tab = i; break; }
    }
    if (tab != _hoverTab) {
        _hoverTab = tab;
    }

    // 卡片悬停：命中就摊开详情。矩形来自上一帧布局，坐标与当前帧一致。
    NSString *card = (tab >= 0) ? nil : [self cardKeyAtPoint:p];
    [self setHoverCardKey:card];

    [self setNeedsDisplay:YES];
}

- (void)mouseExited:(NSEvent *)event {
    _hasMouse = NO;
    if (_hoverTab != -1) {
        _hoverTab = -1;
    }
    // 面板因为展开卡片而改尺寸时，AppKit 有时会在光标其实还落在视图里的时候
    // 补发一次 mouseExited；照着清悬停会出现「展开一下就自己收回去」的闪动。
    // 只有真正离开视图才收。
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (!NSPointInRect(p, self.bounds)) {
        [self setHoverCardKey:nil];
    }
    [self setNeedsDisplay:YES];
}

#pragma mark - 交互

- (void)mouseDown:(NSEvent *)event {
    [self wakeAnimDriver];
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];

    // 告警条：点一下跳到「历史」页看这件事的详情
    if (_alertBadge > 0 && !NSIsEmptyRect(_alertRect) && NSPointInRect(p, _alertRect)) {
        NSArray<NSNumber *> *vis = [self orderedVisiblePages];
        MGPage target = MGPageHistory;
        if (_alertTargetPage >= 0 && _alertTargetPage < MGPageCount &&
            [vis containsObject:@(_alertTargetPage)]) {
            target = (MGPage)_alertTargetPage;
        } else if (![vis containsObject:@(MGPageHistory)]) {
            target = MGPageOverview;
        }
        if (_page != target) {
            _page = target;
            [_cardRects removeAllObjects];
            _hoverCardKey = nil;
            _hoverDetailT = 0;
            [self setNeedsDisplay:YES];
            if (self.onHistoryRangeChanged) self.onHistoryRangeChanged(_historyRange);
            if (self.onLayoutChanged) self.onLayoutChanged();
        }
        return;
    }

    for (NSNumber *n in [self orderedVisiblePages]) {
        int i = n.intValue;
        if (NSPointInRect(p, _tabRects[i]) && _page != (MGPage)i) {
            _page = (MGPage)i;
            // 换页后旧卡片的矩形全部失效，别再拿它做命中
            [_cardRects removeAllObjects];
            _hoverCardKey = nil;
            _hoverDetailT = 0;
            [self setNeedsDisplay:YES];
            if (self.onLayoutChanged) self.onLayoutChanged();
            return;
        }
    }

    // 「历史」页的时间范围 chip
    if (_page == MGPageHistory) {
        for (int i = 0; i < MGHistoryRangeCount; i++) {
            if (NSPointInRect(p, _rangeRects[i]) && _historyRange != (MGHistoryRange)i) {
                _historyRange = (MGHistoryRange)i;
                [_cardRects removeAllObjects];
                _hoverCardKey = nil;
                _hoverDetailT = 0;
                [self setNeedsDisplay:YES];
                if (self.onHistoryRangeChanged) self.onHistoryRangeChanged(_historyRange);
                if (self.onLayoutChanged) self.onLayoutChanged();
                return;
            }
        }

        // 「对比上周」开关（只有 7 天档有这一行）
        if (!NSIsEmptyRect(_compareRect) && NSPointInRect(p, _compareRect)) {
            _compareOn = !_compareOn;
            [self setNeedsDisplay:YES];
            if (self.onHistoryCompareChanged) self.onHistoryCompareChanged(_compareOn);
            return;
        }

        // 点曲线卡：在同类指标之间轮换（功率↔CPU 占用、下行↔上行……）
        for (int i = 0; i < 6; i++) {
            if (!NSPointInRect(p, _metricRects[i])) continue;
            int len = 0;
            while (len < 3 && MGHistorySlotMetric(i, len) != MGMetricCount) len++;
            if (len <= 1) return;

            // 找到当前指标在链上的位置，取下一个
            int cur = 0;
            for (int k = 0; k < len; k++) {
                if (MGHistorySlotMetric(i, k) == _slotMetric[i]) { cur = k; break; }
            }
            _slotMetric[i] = MGHistorySlotMetric(i, (cur + 1) % len);
            [self setNeedsDisplay:YES];
            return;
        }

        // 页脚「清空历史」
        if (NSPointInRect(p, _clearRect)) {
            if (self.onClearHistory) self.onClearHistory();
            return;
        }
    }

    // 「风扇」页：调速卡
    if (_page == MGPageFan) {
        if (!_fanExecutorAvailable) {
            if (!NSIsEmptyRect(_fanInstallRect) && NSPointInRect(p, _fanInstallRect)) {
                if (self.onFanInstallHelper) self.onFanInstallHelper();
                return;
            }
        } else {
            for (int i = 0; i < 3; i++) {
                if (!NSIsEmptyRect(_fanModeRects[i]) && NSPointInRect(p, _fanModeRects[i])) {
                    if (self.fanMode != i) {
                        if (self.onFanModeChanged) self.onFanModeChanged(i);
                    }
                    return;
                }
            }
            if (!NSIsEmptyRect(_fanHandbackRect) && NSPointInRect(p, _fanHandbackRect)) {
                if (self.onFanHandback) self.onFanHandback();
                return;
            }
            if (self.fanMode == 1) {
                if (!NSIsEmptyRect(_fanSliderRect) &&
                    NSPointInRect(p, NSInsetRect(_fanSliderRect, 0, -6))) {
                    _fanSliderDragging = YES;
                    [self fanSliderSetFromPoint:p];
                    return;
                }
                // 快捷档：25 / 50 / 75 / 100%
                const double quicks[4] = {25, 50, 75, 100};
                for (int i = 0; i < 4; i++) {
                    if (!NSIsEmptyRect(_fanQuickRects[i]) && NSPointInRect(p, _fanQuickRects[i])) {
                        [self fanApplyQuickPercent:quicks[i]];
                        return;
                    }
                }
            }
            if (self.fanMode == 2) {
                // 4 套曲线预设
                for (int i = 0; i < 4; i++) {
                    if (!NSIsEmptyRect(_fanPresetRects[i]) && NSPointInRect(p, _fanPresetRects[i])) {
                        [[MGFanControl shared] applyPreset:(MGFanPreset)i];
                        [self setNeedsDisplay:YES];
                        if (self.onFanCurveChanged) self.onFanCurveChanged();
                        return;
                    }
                }
                // 拖拽曲线节点：找最近的一个
                if (!NSIsEmptyRect(_fanCurvePlotRect) &&
                    NSPointInRect(p, NSInsetRect(_fanCurvePlotRect, -12, -12))) {
                    MGFanControl *fc = [MGFanControl shared];
                    CGFloat px = _fanCurvePlotRect.origin.x, py = _fanCurvePlotRect.origin.y;
                    CGFloat pw = _fanCurvePlotRect.size.width, ph = _fanCurvePlotRect.size.height;
                    NSInteger nearest = -1;
                    CGFloat bestDist = 18.0;
                    for (NSInteger i = 0; i < kMGFanCurvePoints; i++) {
                        MGFanCurvePoint pt = [fc curvePointAtIndex:i];
                        CGFloat cxp = px + pw * ((pt.temp - 35.0) / 65.0);
                        CGFloat cyp = py + ph * (1.0 - pt.percent / 100.0);
                        CGFloat d = hypot(p.x - cxp, p.y - cyp);
                        if (d < bestDist) { bestDist = d; nearest = i; }
                    }
                    if (nearest >= 0) {
                        _fanDragPointIndex = nearest;
                        [self setNeedsDisplay:YES];
                        return;
                    }
                }
            }
        }
    }
}

/// 手动定速快捷档
- (void)fanApplyQuickPercent:(double)pct {
    pct = MAX(0.0, MIN(100.0, pct));
    if (fabs(self.fanManualPercent - pct) < 0.01) return;
    self.fanManualPercent = pct;
    [self setNeedsDisplay:YES];
    if (self.onFanManualPercentChanged) self.onFanManualPercentChanged(pct);
}

/// 手动滑块：按 x 在轨道里的位置换算 0–100%，步进 5%
- (void)fanSliderSetFromPoint:(NSPoint)p {
    if (NSIsEmptyRect(_fanSliderRect)) return;
    double f = (p.x - _fanSliderRect.origin.x) / MAX(1.0, _fanSliderRect.size.width);
    f = MAX(0.0, MIN(1.0, f));
    double pct = round(f * 20.0) * 5.0;
    if (pct == self.fanManualPercent) return;
    self.fanManualPercent = pct;
    [self setNeedsDisplay:YES];
    if (self.onFanManualPercentChanged) self.onFanManualPercentChanged(pct);
}

- (void)mouseDragged:(NSEvent *)event {
    if (_page == MGPageFan && _fanSliderDragging) {
        NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
        [self fanSliderSetFromPoint:p];
        return;
    }
    if (_page == MGPageFan && _fanDragPointIndex >= 0 && !NSIsEmptyRect(_fanCurvePlotRect)) {
        NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
        CGFloat px = _fanCurvePlotRect.origin.x, py = _fanCurvePlotRect.origin.y;
        CGFloat pw = _fanCurvePlotRect.size.width, ph = _fanCurvePlotRect.size.height;
        if (pw <= 1 || ph <= 1) return;
        double t = 35.0 + ((p.x - px) / pw) * 65.0;
        double pct = (1.0 - (p.y - py) / ph) * 100.0;
        [[MGFanControl shared] setCurvePoint:(MGFanCurvePoint){t, pct}
                                     atIndex:_fanDragPointIndex commit:NO];
        [self setNeedsDisplay:YES];
    }
}

- (void)mouseUp:(NSEvent *)event {
    _fanSliderDragging = NO;
    if (_fanDragPointIndex >= 0) {
        MGFanControl *fc = [MGFanControl shared];
        MGFanCurvePoint pt = [fc curvePointAtIndex:_fanDragPointIndex];
        [fc setCurvePoint:pt atIndex:_fanDragPointIndex commit:YES];
        _fanDragPointIndex = -1;
        [self setNeedsDisplay:YES];
        if (self.onFanCurveChanged) self.onFanCurveChanged();
    }
}

#pragma mark - 布局

- (CGFloat)layoutPanel:(NSRect)bounds snapshot:(MGSnapshot *)s draw:(BOOL)draw {
    const CGFloat x0 = kMGPad;
    const CGFloat cw = bounds.size.width - kMGPad * 2;
    const CGFloat innerW = cw - kMGCardPad * 2;
    CGFloat y = kMGPad;

    // 每帧重建卡片矩形表（悬停命中用）。draw:NO 的那次也要建，否则首帧鼠标没有命中区。
    [_cardRects removeAllObjects];
    [_cardTints removeAllObjects];

    NSColor *primary   = [NSColor labelColor];
    NSColor *tertiary  = MGTertiary();

    // ================= 表头 =================
    {
        CGFloat iconSize = 20;
        if (draw) {
            NSImage *icon = [[NSBundle mainBundle] imageForResource:@"AppIcon"];
            NSRect iconRect = NSMakeRect(x0, y, iconSize, iconSize);
            if (icon) {
                [NSGraphicsContext saveGraphicsState];
                NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:iconRect
                                                                    xRadius:6 yRadius:6];
                [clip addClip];
                [icon drawInRect:iconRect fromRect:NSZeroRect
                       operation:NSCompositingOperationSourceOver fraction:1.0];
                [NSGraphicsContext restoreGraphicsState];
                [MGCardBorder() setStroke];
                clip.lineWidth = 1;
                [clip stroke];
            } else {
                NSBezierPath *block = [NSBezierPath bezierPathWithRoundedRect:iconRect
                                                                     xRadius:5 yRadius:5];
                [MGAccentPower() setFill];
                [block fill];
            }

            MGDrawText(@"MonitorGent", NSMakeRect(x0 + iconSize + 9, y + 2, 200, 17), 13,
                       primary, NSFontWeightSemibold, NSTextAlignmentLeft, NO);

            NSString *chip = s.chipName.length ? s.chipName : @"Mac";
            if (s.memory.total) {
                chip = [NSString stringWithFormat:@"%@ · %.0f GB", chip,
                        s.memory.total / 1073741824.0];
            }
            MGDrawText(chip, NSMakeRect(x0 + cw - 200, y + 4, 200, 15), 10, tertiary,
                       NSFontWeightMedium, NSTextAlignmentRight, NO);
        }
        y += iconSize + 9;
    }

    // ================= 顶部告警条 =================
    // 菜单栏右上角的红/黄点在面板里必须能读懂：一行说清「什么问题、谁的问题」，点一下跳历史页。
    _alertRect = NSZeroRect;
    if (_alertBadge > 0 && _alertText.length > 0) {
        const CGFloat bh = 26;
        NSRect r = NSMakeRect(x0, y, cw, bh);
        if (draw) {
            NSColor *tint = (_alertBadge == 1) ? MGAccentDanger() : MGAccentWarm();
            NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:r xRadius:8 yRadius:8];
            [[tint colorWithAlphaComponent:0.14] setFill];
            [bp fill];
            [[tint colorWithAlphaComponent:0.38] setStroke];
            bp.lineWidth = 1;
            [bp stroke];

            // 左侧圆点 + 问题描述（过长截断，不换行）
            const CGFloat dot = 6;
            NSRect dotRect = NSMakeRect(x0 + 10, y + (bh - dot) / 2.0, dot, dot);
            [[NSBezierPath bezierPathWithOvalInRect:dotRect] fill]; // 占位，下面用 tint 覆盖
            [[tint colorWithAlphaComponent:1.0] setFill];
            [[NSBezierPath bezierPathWithOvalInRect:dotRect] fill];

            CGFloat tailW = MGTextWidth(@"查看 ›", 9.5, NSFontWeightSemibold, NO) + 12;
            MGDrawText(_alertText, NSMakeRect(x0 + 10 + dot + 7, y + 7, cw - 24 - dot - 7 - tailW, 14),
                       10, primary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
            MGDrawText(@"查看 ›", NSMakeRect(x0 + cw - tailW - 4, y + 7, tailW, 14), 9.5,
                       tint, NSFontWeightSemibold, NSTextAlignmentRight, NO);
        }
        _alertRect = r;
        y += bh + kMGGap;
    }

    // ================= 页签 =================
    // 第一排保留原有页面（概览…风扇），第二排只放「电路」「接口」；两排都沿用同一胶囊轨。
    // 两页都被用户在右键菜单关掉时，退回单排旧布局，不占多余额外高度。
    {
        NSArray<NSNumber *> *pages = [self orderedVisiblePages];
        NSMutableArray<NSNumber *> *row0 = [NSMutableArray array];
        NSMutableArray<NSNumber *> *row1 = [NSMutableArray array];
        for (NSNumber *n in pages) {
            if (n.integerValue < MGPageCircuit) [row0 addObject:n];
            else [row1 addObject:n];
        }
        for (int i = 0; i < MGPageCount; i++) _tabRects[i] = NSZeroRect;

        NSArray<NSArray<NSNumber *> *> *rows = row1.count ? @[row0, row1] : @[row0];
        for (NSUInteger rowIdx = 0; rowIdx < rows.count; rowIdx++) {
            NSArray<NSNumber *> *items = rows[rowIdx];
            if (!items.count) continue;
            NSRect track = NSMakeRect(x0, y, cw, kMGTabH);
            if (draw) {
                NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:track xRadius:10 yRadius:10];
                [MGTrackFill() setFill];
                [tp fill];
            }

            CGFloat segW = cw / MAX(1.0, (CGFloat)items.count);
            for (NSUInteger k = 0; k < items.count; k++) {
                _tabRects[items[k].integerValue] = NSMakeRect(x0 + segW * k, y, segW, kMGTabH);
            }

            if (draw) {
                BOOL selectedInRow = [items containsObject:@(_page)];
                if (selectedInRow) {
                    if (_pillRow != (NSInteger)rowIdx) {
                        _pillReady = NO;
                        _pillRow = (NSInteger)rowIdx;
                    }
                    CGFloat targetX = _tabRects[_page].origin.x + 3;
                    if (!_pillReady) { _pillX = targetX; _pillReady = YES; }

                    for (NSUInteger k = 0; k < items.count; k++) {
                        NSInteger pg = items[k].integerValue;
                        BOOL selected = (_page == (MGPage)pg);
                        BOOL hovered = (_hoverTab == pg);
                        if (!hovered || selected) continue;
                        NSRect pill = NSInsetRect(_tabRects[pg], 3, 3);
                        NSBezierPath *pp = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:8 yRadius:8];
                        [MGSelHover() setFill];
                        [pp fill];
                    }

                    NSRect selPill = NSMakeRect(_pillX, y + 3, segW - 6, kMGTabH - 6);
                    NSBezierPath *sp = [NSBezierPath bezierPathWithRoundedRect:selPill xRadius:8 yRadius:8];
                    NSShadow *shadow = [[NSShadow alloc] init];
                    shadow.shadowColor = [NSColor colorWithWhite:0 alpha:0.28];
                    shadow.shadowBlurRadius = 3;
                    shadow.shadowOffset = NSMakeSize(0, 1);
                    [NSGraphicsContext saveGraphicsState];
                    [shadow set];
                    [MGAccentSystemTint() setFill];
                    [sp fill];
                    [NSGraphicsContext restoreGraphicsState];
                }

                for (NSUInteger k = 0; k < items.count; k++) {
                    NSInteger pg = items[k].integerValue;
                    BOOL selected = (_page == (MGPage)pg);
                    NSRect seg = _tabRects[pg];
                    MGDrawText(MGPageTitle((MGPage)pg),
                               NSMakeRect(seg.origin.x, y + 6, seg.size.width, 15), 11,
                               selected ? [NSColor labelColor] : MGSecondary(),
                               selected ? NSFontWeightSemibold : NSFontWeightMedium,
                               NSTextAlignmentCenter, NO);
                }
            }
            y += kMGTabH;
            if (rowIdx == 0 && rows.count > 1) y += 6;
        }
        y += kMGGap;
    }

    // ================= 各页内容 =================
    // 内容区动效：入场时从上往下铺开；切页时横向滑入 + 淡入。
    // 表头与页签保持不动，只让内容动，才像“换了一页”而不是“整个窗口在晃”。
    BOOL wiping = (draw && _animating && (_reveal < 1 || _pageReveal < 1));
    CGFloat contentTop = y;
    if (wiping) {
        CGFloat rv2 = 1 - powf(1 - _reveal, 3);
        CGFloat pv2 = 1 - powf(1 - _pageReveal, 3);
        [NSGraphicsContext saveGraphicsState];
        [[NSBezierPath bezierPathWithRect:
          NSMakeRect(-70, contentTop, bounds.size.width + 140,
                     (bounds.size.height - contentTop) * rv2)] addClip];
        CGFloat pdx = (1 - pv2) * 30 * _slideDir;
        if (fabs(pdx) > 0.05) {
            CGContextTranslateCTM(NSGraphicsContext.currentContext.CGContext, pdx, 0);
        }
    }

    switch (_page) {
        case MGPageOverview: y = [self layoutOverviewAt:y x0:x0 cw:cw innerW:innerW s:s draw:draw]; break;
        case MGPageMemory:   y = [self layoutMemoryAt:y x0:x0 cw:cw innerW:innerW s:s draw:draw]; break;
        case MGPageBattery:  y = [self layoutBatteryAt:y x0:x0 cw:cw innerW:innerW s:s draw:draw]; break;
        case MGPageIO:       y = [self layoutIOAt:y x0:x0 cw:cw innerW:innerW s:s draw:draw]; break;
        case MGPageSensors:  y = [self layoutSensorsAt:y x0:x0 cw:cw innerW:innerW s:s draw:draw]; break;
        case MGPageHistory:  y = [self layoutHistoryAt:y x0:x0 cw:cw innerW:innerW s:s draw:draw]; break;
        case MGPageFan:      y = [self layoutFanAt:y x0:x0 cw:cw innerW:innerW s:s draw:draw]; break;
        case MGPageCircuit:  y = [self layoutCircuitAt:y x0:x0 cw:cw innerW:innerW s:s draw:draw]; break;
        case MGPagePorts:    y = [self layoutPortsAt:y x0:x0 cw:cw innerW:innerW s:s draw:draw]; break;
        default: break;
    }

    // ================= 页脚 =================
    y += 2;
    if (draw) {
        NSString *left = [NSString stringWithFormat:@"刷新 %@", self.refreshText ?: @"1.0s"];
        MGDrawText(left, NSMakeRect(x0 + 2, y, 180, 13), 9.5, tertiary,
                   NSFontWeightRegular, NSTextAlignmentLeft, NO);
        // 兜底写 dev：直接用裸二进制离屏渲染时没有 bundle Info.plist，
        // 写死版本号会随发版过期、误导排查
        NSString *ver = [NSString stringWithFormat:@"v%@ · 右键更多",
                         [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"dev"];
        MGDrawText(ver, NSMakeRect(x0 + cw - 182, y, 180, 13), 9.5, tertiary,
                   NSFontWeightRegular, NSTextAlignmentRight, NO);
    }
    y += 13 + kMGPad;

    // 悬停描边画在最后：盖在卡片内容上，才不会被后续卡片底色压住
    if (draw && _hoverCardKey) {
        NSValue *v = _cardRects[_hoverCardKey];
        if (v) {
            NSColor *tint = _cardTints[_hoverCardKey] ?: MGAccentPower();
            MGDrawCardHoverRing(v.rectValue, tint, MAX(0.45, _hoverDetailT));
        }
    }

    if (wiping) [NSGraphicsContext restoreGraphicsState];

    return y;
}

@end
