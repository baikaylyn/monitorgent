//
//  MGPanelView.m
//  MonitorGent
//
//  面板是手绘布局：一条自顶向下的游标走完，draw = NO 时只算高度。
//  五页：概览（功率/温度/CPU）、内存（环+分段+分页+进程）、电池、I/O（网络/磁盘）、传感器。
//  每张卡的高度在块首用常量算出，卡片底色必须先画，再画内容。
//

#import "MGPanelView.h"
#include <math.h>

#import "MGTheme.h"
#import "MGDraw.h"

@implementation MGPanelView {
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
    NSUInteger _tempRowLimit;   // 逐点温度最多显示几行；由 maxHeight 动态收敛
    NSUInteger _cpuRowLimit;   // CPU 占用排行最多显示几行；由 maxHeight 动态收敛

    // 卡片悬停展开：鼠标停在哪张卡上，就把那张卡的详情行摊开。
    // _cardRects/_cardTints 每帧布局时重建，命中测试用的就是上一帧的真实坐标。
    NSMutableDictionary<NSString *, NSValue *> *_cardRects;
    NSMutableDictionary<NSString *, NSColor *> *_cardTints;
    NSString *_hoverCardKey;
    CGFloat _hoverDetailT;      // 详情行的淡入进度 0→1（只影响透明度，不参与布局）

    // 连续动效
    CGFloat _scrollPhase;      // 趋势图滚动
    CGFloat _pillX, _pillV;    // 页签指示器弹簧
    BOOL _pillReady;
    CGFloat _heroPrev, _heroCur, _heroT;   // 主数值上下滑动
    CGFloat _slideDir;                     // 切页方向：+1 向右、-1 向左
    NSPoint _mousePoint;                   // 鼠标位置（镜面高光跟随）
    NSPoint _specPoint;                    // 高光当前位置（缓动跟随鼠标）
    BOOL _hasMouse;
    BOOL _heroReady;
    CFTimeInterval _lastTick;
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    self = [super initWithFrame:frameRect];
    if (self) {
        _powerHistory = @[];
        _tempHistory = @[];
        _memoryHistory = @[];
        _cpuUserHistory = @[];
        _cpuSystemHistory = @[];
        _netDownHistory = @[];
        _netUpHistory = @[];
        _diskReadHistory = @[];
        _diskWriteHistory = @[];
        _refreshText = @"1.0s";
        _page = MGPageOverview;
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
        _heroT = 1;
        _refreshInterval = 1.0;
        _maxHeight = 0;
        _tempRowLimit = 20;
        _cpuRowLimit = 6;
        _glassEnabled = YES;
        self.wantsLayer = YES;
    }
    return self;
}

- (BOOL)isFlipped { return YES; }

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
    _scrollPhase = 0;   // 新样本到达：趋势图重新从右往左滑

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
    if (_glassEnabled) {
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
    gMGPulse = _animating ? _pulse : 1.0;
    gMGScrollPhase = _animating ? _scrollPhase : 1.0;
    [self layoutPanel:self.bounds snapshot:eased draw:YES];
    gMGRingSweep = 1.0;
    gMGScrollPhase = 1.0;

    CGContextRestoreGState(ctx);
}

#pragma mark - 动效

/// 指数缓动：每帧向目标靠拢 k，差值足够小时直接吸附，避免永远逼近
static double MGEaseTo(NSMutableDictionary *store, NSString *key, double target, double k) {
    if (isnan(target)) return target;
    NSNumber *cur = store[key];
    if (!cur) { store[key] = @(target); return target; }
    double v = cur.doubleValue;
    double next = v + (target - v) * k;
    if (fabs(target - next) < 1e-3 * MAX(1.0, fabs(target)) * 0.01) next = target;
    store[key] = @(next);
    return next;
}

#define MG_EASE(field, expr) MGEaseTo(_eased, field, (expr), 0.22)

/// 把数值缓动后的副本交给绘制，避免每处 layout 都写一遍插值
- (MGSnapshot *)easedSnapshot {
    MGSnapshot *src = _snapshot;
    if (!src || !_animating) return src;

    MGSnapshot *d = [[MGSnapshot alloc] init];
    d.chipName = src.chipName;
    d.hasBattery = src.hasBattery;
    d.coreUsage = src.coreUsage;
    d.coreUser = src.coreUser;
    d.coreSystem = src.coreSystem;
    d.topProcesses = src.topProcesses;
    d.topCPUProcesses = src.topCPUProcesses;
    d.volumes = src.volumes;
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
    return d;
}

- (void)setAnimating:(BOOL)animating {
    if (getenv("MG_DEBUG_ANIM")) fprintf(stderr, "[anim] setAnimating %d\n", (int)animating);
    _animating = animating;
    if (animating) {
        _reveal = 0;
        _pageReveal = 1;
        _lastTick = 0;
        // 每次弹出都从「没有悬停」开始：上一次关窗时鼠标可能停在某张卡上，
        // 不清理的话重开面板会看到一张凭空展开的卡。
        BOOL hadHover = (_hoverCardKey != nil);
        _hoverCardKey = nil;
        _hoverDetailT = 0;
        [_eased removeAllObjects];   // 首帧直接对齐真实值，只做淡入不做数字滚动
        [self startAnimDriver];
        if (hadHover && self.onLayoutChanged) self.onLayoutChanged();
    } else {
        [self stopAnimDriver];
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

    // 趋势图：一个刷新周期内从右滑到左，几乎全程都在动
    CGFloat cycle = MAX(0.3, _refreshInterval);
    if (_scrollPhase < 1) _scrollPhase = MIN(1, _scrollPhase + dt / cycle);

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

    // 入场/切页/弹簧阶段跑 60fps；常驻的流光与滚动 30fps 足够，省一半重绘
    if (!entering) {
        _idleTick++;
        if (_idleTick % 2) return;
    } else {
        _idleTick = 0;
    }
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
    for (int i = 0; i < MGPageCount; i++) {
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
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    for (int i = 0; i < MGPageCount; i++) {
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

    // ================= 页签 =================
    {
        NSRect track = NSMakeRect(x0, y, cw, kMGTabH);
        if (draw) {
            NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:track xRadius:10 yRadius:10];
            [MGTrackFill() setFill];
            [tp fill];
        }

        NSArray<NSString *> *titles = @[@"概览", @"内存", @"电池", @"I/O", @"传感器"];
        CGFloat segW = cw / titles.count;
        for (NSUInteger i = 0; i < titles.count; i++) {
            _tabRects[i] = NSMakeRect(x0 + segW * i, y, segW, kMGTabH);
        }

        if (draw) {
            // 选中指示器用弹簧定位，切页时在几个页签之间滑过去
            CGFloat targetX = _tabRects[_page].origin.x + 3;
            if (!_pillReady) { _pillX = targetX; _pillReady = YES; }

            for (NSUInteger i = 0; i < titles.count; i++) {
                BOOL selected = (_page == (MGPage)i);
                BOOL hovered = (_hoverTab == (NSInteger)i);
                if (!hovered || selected) continue;
                NSRect pill = NSInsetRect(_tabRects[i], 3, 3);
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

            for (NSUInteger i = 0; i < titles.count; i++) {
                BOOL selected = (_page == (MGPage)i);
                NSRect seg = _tabRects[i];
                MGDrawText(titles[i], NSMakeRect(seg.origin.x, y + 6, seg.size.width, 15), 11,
                           selected ? [NSColor labelColor] : MGSecondary(),
                           selected ? NSFontWeightSemibold : NSFontWeightMedium,
                           NSTextAlignmentCenter, NO);
            }
        }
        y = NSMaxY(track) + kMGGap;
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

#pragma mark - 页：概览

- (CGFloat)layoutOverviewAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                          s:(MGSnapshot *)s draw:(BOOL)draw {
    NSColor *primary   = [NSColor labelColor];
    NSColor *secondary = MGSecondary();
    NSColor *tertiary  = MGTertiary();

    // ---------- 功率 ----------
    {
        NSString *key = @"ov.power";
        const CGFloat titleH = 16, bigH = 28, sparkH = 40, flowH = 100, flowNoteH = 13, sparkPad = 16;
        CGFloat extra = [self hoverExtraForCard:key cells:6];
        CGFloat cardH = kMGCardPad + titleH + bigH + sparkPad + sparkH + 10 + flowH + flowNoteH
                      + kMGCardPad + extra;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentPower()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            MGDrawText(@"整机功率", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5,
                       secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
            if (s) {
                NSMutableArray<NSString *> *aux = [NSMutableArray array];
                if (!isnan(s.power.adapterV)) [aux addObject:[NSString stringWithFormat:@"%.1f V", s.power.adapterV]];
                if (!isnan(s.power.adapterA)) [aux addObject:[NSString stringWithFormat:@"%.2f A", s.power.adapterA]];
                NSString *right = aux.count
                    ? [NSString stringWithFormat:@"适配器 %@", [aux componentsJoinedByString:@" · "]]
                    : (s.power.onAC ? @"已接电源" : @"电池供电");
                MGDrawText(right, NSMakeRect(x0 + cw - kMGCardPad - 200, cy, 200, 14), 10,
                           tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
            }
        }
        cy += titleH;

        CGFloat bigSize = 30;
        double heroValue = _heroReady ? _heroCur : (s ? s.power.wallW : NAN);
        NSString *big = isnan(heroValue) ? @"—" : MGWatts(heroValue);
        if (draw) {
            NSRect numRect = NSMakeRect(x0 + kMGCardPad - 2, cy - 3, 170, bigSize + 8);
            BOOL sliding = (_animating && _heroT < 1 && !isnan(_heroPrev) &&
                            fabs(_heroPrev - heroValue) > 0.001);
            if (sliding) {
                // 旧值向上滑出、新值从下方滑入，截在数字自身的区域里
                CGFloat e = 1 - powf(1 - _heroT, 3);
                CGFloat rise = bigSize * 0.85;
                [NSGraphicsContext saveGraphicsState];
                [[NSBezierPath bezierPathWithRect:NSMakeRect(numRect.origin.x, numRect.origin.y,
                                                             numRect.size.width, bigSize + 4)] addClip];
                NSString *prevStr = MGWatts(_heroPrev);
                MGDrawText(prevStr, NSMakeRect(numRect.origin.x, numRect.origin.y - e * rise,
                                               numRect.size.width, numRect.size.height),
                           bigSize, [primary colorWithAlphaComponent:(1 - e) * 0.85],
                           NSFontWeightSemibold, NSTextAlignmentLeft, YES);
                MGDrawText(big, NSMakeRect(numRect.origin.x, numRect.origin.y + (1 - e) * rise,
                                           numRect.size.width, numRect.size.height),
                           bigSize, [primary colorWithAlphaComponent:e],
                           NSFontWeightSemibold, NSTextAlignmentLeft, YES);
                [NSGraphicsContext restoreGraphicsState];
            } else {
                MGDrawText(big, numRect, bigSize, primary, NSFontWeightSemibold,
                           NSTextAlignmentLeft, YES);
            }

            // 数值刚换完时闪一下白，明确告诉用户“这个数变了”
            if (_animating && _heroT > 0.55 && _heroT < 1) {
                CGFloat flash = (1 - (_heroT - 0.55) / 0.45) * 0.55;
                MGDrawText(big, numRect, bigSize,
                           [NSColor colorWithWhite:1.0 alpha:flash],
                           NSFontWeightSemibold, NSTextAlignmentLeft, YES);
            }
            CGFloat w = MGTextWidth(big, bigSize, NSFontWeightSemibold, YES);
            MGDrawText(@"W", NSMakeRect(x0 + kMGCardPad + w + 2, cy + bigSize - 16, 24, 16), 12,
                       secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
        }
        cy += bigH;

        NSRect spark = NSMakeRect(x0 + kMGCardPad, cy + 6, innerW, sparkH);
        if (draw) MGDrawSparkline(self.powerHistory, spark, MGAccentPower());
        cy = NSMaxY(spark) + 10;

        // 功率分流（桑基）：输入 → CPU/GPU/ANE/DRAM/其他/电池
        if (draw) {
            double inputW = s ? s.power.wallW : NAN;
            double sysW   = s ? s.power.systemLoadW : NAN;
            double battIn = 0;
            if (s && !isnan(inputW) && !isnan(sysW) && inputW > sysW + 0.05 && s.battery.charging) {
                battIn = inputW - sysW;      // 充电中：多出来的那部分是充进电池的
            }
            NSRect flow = NSMakeRect(x0 + kMGCardPad, cy, innerW, flowH);
            MGDrawPowerFlow(flow, inputW, sysW,
                            s ? s.power.cpuW : NAN, s ? s.power.gpuW : NAN,
                            s ? s.power.aneW : NAN, s ? s.power.dramW : NAN,
                            battIn, s ? s.power.onAC : YES);
        }
        cy += flowH;
        if (draw) {
            MGDrawText(@"其他 = 屏幕 / SSD / 风扇 / 转换损耗", NSMakeRect(x0 + kMGCardPad, cy + 2, innerW, 10),
                       8.5, tertiary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
        }
        cy += flowNoteH;

        // 悬停详情：均值/峰值、电池净功率、适配器额定、SoC 与「其他」拆分
        if ([self isCardHovered:key] && draw && s) {
            double sum = 0, peak = NAN;
            int n = 0;
            for (NSNumber *v in self.powerHistory) {
                double d = v.doubleValue;
                if (isnan(d)) continue;
                sum += d; n++;
                if (isnan(peak) || d > peak) peak = d;
            }
            double avg = n ? sum / n : NAN;
            double soc = s.power.socW;
            double sysW = s.power.systemLoadW;
            double other = (!isnan(sysW) && !isnan(soc)) ? MAX(0.0, sysW - soc) : NAN;
            NSString *batt = isnan(s.battery.chargeW)
                ? @"—"
                : (fabs(s.battery.chargeW) < 0.05 ? @"未充放"
                   : [NSString stringWithFormat:@"%@ %+.1f W",
                      s.battery.chargeW > 0 ? @"充" : @"放", s.battery.chargeW]);
            NSArray *cells = @[
                @[@"近期均值", isnan(avg) ? @"—" : [NSString stringWithFormat:@"%@ W", MGWatts(avg)]],
                @[@"峰值",     isnan(peak) ? @"—" : [NSString stringWithFormat:@"%@ W", MGWatts(peak)]],
                @[@"电池", batt],
                @[@"适配器", s.adapterWatts > 0 ? [NSString stringWithFormat:@"%d W", s.adapterWatts] : @"—"],
                @[@"SoC",  isnan(soc) ? @"—" : [NSString stringWithFormat:@"%@ W", MGWatts(soc)]],
                @[@"其他", isnan(other) ? @"—" : [NSString stringWithFormat:@"%@ W", MGWatts(other)]],
            ];
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 温度 ----------
    {
        // 显示「该组传感器的平均值」，而不是最高值——单核偶尔睿频会把最高值顶上去，
        // 读数会看着乱跳；平均值才代表这台机器当前的温度水平。条形画 min–max 区间。
        struct { const char *label; int group; double fallback; } rows[] = {
            {"CPU-P", 0, s ? s.temps.cpuP : NAN},
            {"CPU-E", 1, s ? s.temps.cpuE : NAN},
            {"GPU",   2, s ? s.temps.gpu : NAN},
            {"电池",   3, s ? s.temps.battery : NAN},
            {"SSD",   4, s ? s.temps.ssd : NAN},
            {"内存",   5, s ? s.temps.memoryIO : NAN},
        };
        const int total = 6, cols = 3;
        CGFloat colGap = 8;
        CGFloat cellW = (innerW - colGap * (cols - 1)) / cols;
        CGFloat cellH = 40, rowGap = 4;

        int available = 0;
        for (int i = 0; i < total; i++) {
            double v = s ? (s.tempStats.group[rows[i].group].count ? s.tempStats.group[rows[i].group].avg
                                                                   : rows[i].fallback) : NAN;
            if (isnan(v) && s) continue;
            available++;
        }
        if (available == 0) available = total;
        int gridRows = (available + cols - 1) / cols;
        CGFloat gridH = (cellH + rowGap) * gridRows - rowGap;

        const CGFloat titleH = 18;
        NSString *key = @"ov.temp";
        CGFloat extra = [self hoverExtraForCard:key cells:6];
        CGFloat cardH = kMGCardPad + titleH + gridH + kMGCardPad + extra;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentWarm()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            MGDrawText(@"温度", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5,
                       secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
            if (s && s.cpu.total > 0.001) {
                NSString *load = [NSString stringWithFormat:@"CPU 负载 %.0f%%", s.cpu.total * 100];
                MGDrawText(load, NSMakeRect(x0 + cw - kMGCardPad - 160, cy, 160, 14), 10,
                           tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
            }
        }
        cy += titleH;

        // 先遍历一遍收集全机温度区间，条形量程按实测自适应（不再写死 25–100°C）
        double gMin = NAN, gMax = NAN; BOOL hasTemp = NO;
        for (int i = 0; i < total; i++) {
            MGTempStat st = s ? s.tempStats.group[rows[i].group] : (MGTempStat){NAN, NAN, NAN, 0};
            if (st.count > 0 && !isnan(st.min)) {
                hasTemp = YES;
                gMin = isnan(gMin) ? st.min : MIN(gMin, st.min);
                gMax = isnan(gMax) ? st.max : MAX(gMax, st.max);
            }
        }
        double tLo = 25.0, tHi = 100.0;
        MGTempAutoRange(gMin, gMax, hasTemp, &tLo, &tHi);

        int drawn = 0;
        for (int i = 0; i < total; i++) {
            MGTempStat st = s ? s.tempStats.group[rows[i].group] : (MGTempStat){NAN, NAN, NAN, 0};
            double v = st.count > 0 ? st.avg : rows[i].fallback;
            if (isnan(v) && s) continue;
            int col = drawn % cols;
            int row = drawn / cols;
            CGFloat cx = x0 + kMGCardPad + (cellW + colGap) * col;
            CGFloat ry = cy + (cellH + rowGap) * row;

            if (draw) {
                MGDrawText([NSString stringWithUTF8String:rows[i].label],
                           NSMakeRect(cx, ry, cellW, 12), 9.5, tertiary,
                           NSFontWeightMedium, NSTextAlignmentLeft, NO);
                NSString *val = MGTemp(v);
                NSColor *vc = MGTempColor(v);
                MGDrawText(val, NSMakeRect(cx, ry + 12, cellW - 12, 17), 14, vc,
                           NSFontWeightSemibold, NSTextAlignmentLeft, YES);
                CGFloat vw = MGTextWidth(val, 14, NSFontWeightSemibold, YES);
                MGDrawText(@"°C", NSMakeRect(cx + vw + 1, ry + 16, 14, 12), 9, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
                NSRect bar = NSMakeRect(cx, ry + cellH - 6, cellW - 6, 3);
                if (st.count > 1) {
                    MGDrawRangeBar(bar, st.min, st.max, st.avg, tLo, tHi, vc);
                } else {
                    MGDrawBar(bar, (v - tLo) / (tHi - tLo), vc);
                }
            }
            drawn++;
        }

        // 悬停详情：最高/最低是哪一路、全机平均、传感器数量
        if ([self isCardHovered:key] && draw && s) {
            double hiV = NAN, loV = NAN;
            NSString *hiName = @"—", *loName = @"—";
            double sum = 0; int n = 0, sensors = 0, hot = 0;
            for (int i = 0; i < total; i++) {
                MGTempStat st = s.tempStats.group[rows[i].group];
                if (st.count == 0 || isnan(st.avg)) continue;
                NSString *nm = [NSString stringWithUTF8String:rows[i].label];
                if (isnan(hiV) || st.avg > hiV) { hiV = st.avg; hiName = nm; }
                if (isnan(loV) || st.avg < loV) { loV = st.avg; loName = nm; }
                if (st.avg >= 80) hot++;
                sum += st.avg; n++;
                sensors += st.count;
            }
            NSString *hi = isnan(hiV) ? @"—" : [NSString stringWithFormat:@"%@ %.0f°", hiName, hiV];
            NSString *lo = isnan(loV) ? @"—" : [NSString stringWithFormat:@"%@ %.0f°", loName, loV];
            NSArray *cells = @[
                @[@"最高", hi, isnan(hiV) ? tertiary : MGTempColor(hiV)],
                @[@"最低", lo, isnan(loV) ? tertiary : MGTempColor(loV)],
                @[@"分组平均", n ? [NSString stringWithFormat:@"%.0f°", sum / n] : @"—"],
                @[@"传感器", [NSString stringWithFormat:@"%d 个 / %d 组", sensors, n], tertiary],
                @[@"超 80°C", [NSString stringWithFormat:@"%d 组", hot],
                  hot > 0 ? MGAccentDanger() : tertiary],
                @[@"CPU 负载", [NSString stringWithFormat:@"%.0f%%", s.cpu.total * 100]],
            ];
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- CPU 频率 + 每核 ----------
    {
        NSString *key = @"ov.cpu";
        const CGFloat titleH = 18, freqH = 30, chartH = 54, sparkH = 34;
        CGFloat extra = [self hoverExtraForCard:key cells:6];
        CGFloat cardH = kMGCardPad + titleH + freqH + chartH + sparkH + kMGCardPad + extra;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentMem()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            MGDrawText(@"CPU", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5,
                       secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
            if (s) {
                NSString *right = [NSString stringWithFormat:@"用户 %.0f%%  ·  系统 %.0f%%",
                                   s.cpu.user * 100, s.cpu.system * 100];
                MGDrawText(right, NSMakeRect(x0 + cw - kMGCardPad - 180, cy, 180, 14), 10,
                           tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
            }
        }
        cy += titleH;

        // 集群频率：P 核 / E 核各一栏，条长为相对最高档的比例
        if (draw) {
            struct { const char *label; double mhz; double max; } clusters[] = {
                {"P 核", s ? s.cpuFreqPMHz : NAN, s ? s.cpuFreqPMaxMHz : NAN},
                {"E 核", s ? s.cpuFreqEMHz : NAN, s ? s.cpuFreqEMaxMHz : NAN},
            };
            CGFloat half = innerW / 2;
            for (int i = 0; i < 2; i++) {
                CGFloat fx = x0 + kMGCardPad + half * i;
                CGFloat fw = half - 12;
                BOOL has = !isnan(clusters[i].mhz);
                MGDrawText([NSString stringWithUTF8String:clusters[i].label],
                           NSMakeRect(fx, cy + 1, 30, 13), 9.5, tertiary,
                           NSFontWeightMedium, NSTextAlignmentLeft, NO);
                NSString *val = has
                    ? [NSString stringWithFormat:@"%.2f GHz", clusters[i].mhz / 1000.0]
                    : @"—";
                MGDrawText(val, NSMakeRect(fx + 28, cy - 1, fw - 28, 16), 12.5,
                           has ? primary : tertiary, NSFontWeightSemibold,
                           NSTextAlignmentRight, YES);
                double frac = has && clusters[i].max > 1
                    ? clusters[i].mhz / clusters[i].max : 0;
                MGDrawBar(NSMakeRect(fx, cy + 18, fw, 3), frac, MGAccentMem());
            }
        }
        cy += freqH;

        NSArray<NSNumber *> *cores = s.coreUsage ?: @[];
        NSArray<NSNumber *> *users = s.coreUser ?: @[];
        NSArray<NSNumber *> *syss  = s.coreSystem ?: @[];

        if (draw) {
            if (cores.count == 0) {
                MGDrawText(@"等待采样…", NSMakeRect(x0 + kMGCardPad, cy + 18, innerW, 16), 10,
                           tertiary, NSFontWeightRegular, NSTextAlignmentCenter, NO);
            } else {
                CGFloat gap = 4;
                CGFloat barW = (innerW - gap * (cores.count - 1)) / cores.count;
                for (NSUInteger i = 0; i < cores.count; i++) {
                    CGFloat bx = x0 + kMGCardPad + (barW + gap) * i;
                    NSRect track = NSMakeRect(bx, cy, barW, chartH);
                    NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:track
                                                                      xRadius:2.5 yRadius:2.5];
                    [MGTrackFill() setFill];
                    [tp fill];

                    double u = i < users.count ? users[i].doubleValue : 0;
                    double sy = i < syss.count ? syss[i].doubleValue : 0;
                    double hUser = chartH * MIN(1.0, u);
                    double hSys = chartH * MIN(1.0, sy);

                    [NSGraphicsContext saveGraphicsState];
                    [tp addClip];
                    // 从底部往上堆：先系统（粉），再用户（蓝）
                    if (hSys > 0.4) {
                        [MGAccentSystem() setFill];
                        NSRectFill(NSMakeRect(bx, NSMaxY(track) - hSys, barW, hSys));
                    }
                    if (hUser > 0.4) {
                        [MGAccentMem() setFill];
                        NSRectFill(NSMakeRect(bx, NSMaxY(track) - hSys - hUser, barW, hUser));
                    }
                    [NSGraphicsContext restoreGraphicsState];
                }
            }
        }
        cy += chartH;

        // CPU 负载趋势：用户 / 系统共用 0…100% 纵轴，避免两条曲线各缩放后误导
        if (draw) {
            MGDrawSparklineScaled(self.cpuSystemHistory, NSMakeRect(x0 + kMGCardPad, cy, innerW, sparkH),
                                  MGAccentSystem(), 1.0);
            MGDrawSparklineScaled(self.cpuUserHistory, NSMakeRect(x0 + kMGCardPad, cy, innerW, sparkH),
                                  MGAccentMem(), 1.0);
        }
        cy += sparkH;

        // 悬停详情：空闲/最低核心、最忙核心、集群峰值频率
        if ([self isCardHovered:key] && draw && s) {
            double busyV = 0;
            NSInteger busyIdx = -1, active = 0;
            for (NSUInteger i = 0; i < cores.count; i++) {
                double v = cores[i].doubleValue;
                if (v > busyV) { busyV = v; busyIdx = (NSInteger)i; }
                if (v > 0.05) active++;
            }
            double minV = 1.0;
            for (NSNumber *v in cores) minV = MIN(minV, v.doubleValue);
            double idle = MAX(0.0, 1.0 - s.cpu.total);
            NSArray *cells = @[
                @[@"空闲",   [NSString stringWithFormat:@"%.0f%%", idle * 100]],
                @[@"最低核心", cores.count ? [NSString stringWithFormat:@"%.0f%%", minV * 100] : @"—"],
                @[@"最忙核心", busyIdx >= 0
                    ? [NSString stringWithFormat:@"#%ld %.0f%%", (long)busyIdx + 1, busyV * 100] : @"—"],
                @[@"活跃核心", [NSString stringWithFormat:@"%ld / %lu", (long)active,
                                 (unsigned long)cores.count]],
                @[@"P 核峰值", s.cpuFreqPMaxMHz > 1
                    ? [NSString stringWithFormat:@"%.2f GHz", s.cpuFreqPMaxMHz / 1000.0] : @"—"],
                @[@"E 核峰值", s.cpuFreqEMaxMHz > 1
                    ? [NSString stringWithFormat:@"%.2f GHz", s.cpuFreqEMaxMHz / 1000.0] : @"—"],
            ];
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- GPU ----------
    {
        NSString *key = @"ov.gpu";
        const CGFloat titleH = 18, barRowH = 20, memRowH = 16;
        CGFloat extra = [self hoverExtraForCard:key cells:4];
        CGFloat cardH = kMGCardPad + titleH + barRowH + memRowH + kMGCardPad + extra;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentViolet()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            MGDrawText(@"GPU", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5,
                       secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
            if (s) {
                NSMutableArray<NSString *> *meta = [NSMutableArray array];
                if (s.gpuCoreCount > 0) [meta addObject:[NSString stringWithFormat:@"%d 核", s.gpuCoreCount]];
                if (!isnan(s.displayHz)) [meta addObject:[NSString stringWithFormat:@"%.0f Hz", s.displayHz]];
                MGDrawText([meta componentsJoinedByString:@" · "],
                           NSMakeRect(x0 + cw - kMGCardPad - 180, cy, 180, 14), 10,
                           tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
            }
        }
        cy += titleH;

        if (draw && s) {
            double util = s.gpuUtil < 0 ? 0 : s.gpuUtil;
            CGFloat barW = innerW - 52;
            MGDrawBar(NSMakeRect(x0 + kMGCardPad, cy + 7, barW, 5), util, MGAccentViolet());
            MGDrawText(s.gpuUtil < 0 ? @"—" : [NSString stringWithFormat:@"%.0f%%", util * 100],
                       NSMakeRect(x0 + cw - kMGCardPad - 46, cy + 2, 46, 15), 12,
                       s.gpuUtil < 0 ? tertiary : primary, NSFontWeightSemibold,
                       NSTextAlignmentRight, YES);
        }
        cy += barRowH;

        if (draw && s) {
            NSString *mem = s.gpuMemUsed
                ? [NSString stringWithFormat:@"显存 %@ 在用 · %@ 已分配",
                   MGBytesShort((double)s.gpuMemUsed), MGBytesShort((double)s.gpuMemAllocated)]
                : @"显存 —";
            MGDrawText(mem, NSMakeRect(x0 + kMGCardPad, cy - 2, innerW, 13), 9.5, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
        }
        cy += memRowH;

        // 悬停详情：温度 / 刷新上限 / 显存余量
        if ([self isCardHovered:key] && draw && s) {
            MGTempStat st = s.tempStats.group[2];
            double t = st.count ? st.avg : s.temps.gpu;
            NSString *tempStr = isnan(t) ? @"—" : [NSString stringWithFormat:@"%.1f°C", t];
            NSString *memLeft = s.gpuMemAllocated > s.gpuMemUsed
                ? MGBytesShort((double)(s.gpuMemAllocated - s.gpuMemUsed)) : @"—";
            NSArray *cells = @[
                @[@"温度", tempStr, isnan(t) ? tertiary : MGTempColor(t)],
                @[@"刷新上限", isnan(s.displayHz) ? @"—"
                    : [NSString stringWithFormat:@"%.0f Hz", s.displayHz]],
                @[@"显存余量", memLeft],
                @[@"已分配", s.gpuMemAllocated ? MGBytesShort((double)s.gpuMemAllocated) : @"—"],
            ];
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 进程 CPU 排行 ----------
    {
        NSString *key = @"ov.cpu.procs";
        NSArray<MGProcessInfo *> *procs = s.topCPUProcesses ?: @[];
        const CGFloat titleH = 18, rowH = 27;
        NSUInteger cpuShown = MIN(procs.count, _cpuRowLimit);
        CGFloat extra = [self hoverExtraForCard:key cells:4];
        CGFloat cardH = kMGCardPad + titleH + rowH * MAX((CGFloat)1, (CGFloat)cpuShown)
                      + kMGCardPad + extra;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentWarm()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            MGDrawText(@"CPU 占用排行", NSMakeRect(x0 + kMGCardPad, cy, 160, 14), 10.5,
                       secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
            MGDrawText(@"% · 驻留", NSMakeRect(x0 + cw - kMGCardPad - 100, cy, 100, 14), 10,
                       tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;

        double maxCPU = 0;
        for (MGProcessInfo *p in procs) maxCPU = MAX(maxCPU, p.cpuPercent);

        if (!procs.count && draw) {
            MGDrawText(@"等待采样…", NSMakeRect(x0 + kMGCardPad, cy + 4, innerW, 16), 10,
                       tertiary, NSFontWeightRegular, NSTextAlignmentCenter, NO);
        }

        for (NSUInteger i = 0; i < cpuShown; i++) {
            MGProcessInfo *p = procs[i];
            CGFloat ry = cy + rowH * i;
            if (!draw) continue;

            if (maxCPU > 0) {
                double f = p.cpuPercent / maxCPU;
                NSRect band = NSMakeRect(x0 + kMGCardPad, ry + 2,
                                         MAX((innerW - 2) * f, 2), rowH - 4);
                [[MGAccentWarm() colorWithAlphaComponent:0.10] setFill];
                NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:band
                                                                  xRadius:5 yRadius:5];
                [bp fill];
            }

            NSRect iconRect = NSMakeRect(x0 + kMGCardPad, ry + 4, 16, 16);
            if (p.icon) {
                [p.icon drawInRect:iconRect fromRect:NSZeroRect
                         operation:NSCompositingOperationSourceOver fraction:1.0];
            } else {
                NSBezierPath *ph = [NSBezierPath bezierPathWithRoundedRect:iconRect
                                                                  xRadius:4 yRadius:4];
                [MGTrackFill() setFill];
                [ph fill];
                NSString *initial = p.name.length ? [p.name substringToIndex:1] : @"?";
                MGDrawText(initial, iconRect, 8.5, tertiary,
                           NSFontWeightMedium, NSTextAlignmentCenter, NO);
            }

            CGFloat valueW = 62, memW = 52;
            CGFloat nameW = innerW - 16 - 8 - valueW - memW - 12;
            MGDrawText(p.name, NSMakeRect(x0 + kMGCardPad + 24, ry + 5, nameW, 15), 11,
                       [NSColor labelColor], NSFontWeightRegular, NSTextAlignmentLeft, NO);
            NSString *cpu = p.cpuPercent < 10
                ? [NSString stringWithFormat:@"%.1f%%", p.cpuPercent]
                : [NSString stringWithFormat:@"%.0f%%", p.cpuPercent];
            MGDrawText(cpu, NSMakeRect(x0 + cw - kMGCardPad - valueW - memW, ry + 5, valueW - 6, 15),
                       10, p.cpuPercent >= 50 ? MGAccentWarm() : secondary,
                       NSFontWeightMedium, NSTextAlignmentRight, YES);
            MGDrawText(MGBytesShort((double)p.residentBytes),
                       NSMakeRect(x0 + cw - kMGCardPad - memW, ry + 5, memW, 15), 9.5,
                       tertiary, NSFontWeightRegular, NSTextAlignmentRight, YES);
        }
        cy += rowH * MAX((CGFloat)1, (CGFloat)cpuShown);

        if ([self isCardHovered:key] && draw && s) {
            double sum = 0;
            for (MGProcessInfo *p in procs) sum += p.cpuPercent;
            NSArray *cells = @[
                @[@"上榜合计", procs.count ? [NSString stringWithFormat:@"%.0f%%", sum] : @"—"],
                @[@"进程总数", [NSString stringWithFormat:@"%d", s.processCount]],
                @[@"最忙进程", procs.count ? procs[0].name : @"—"],
                @[@"系统负载", isnan(s.load1) ? @"—"
                    : [NSString stringWithFormat:@"%.2f", s.load1]],
            ];
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH + kMGGap;
    }

    return y;
}

#pragma mark - 页：内存

- (CGFloat)layoutMemoryAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                        s:(MGSnapshot *)s draw:(BOOL)draw {
    NSColor *secondary = MGSecondary();
    NSColor *tertiary  = MGTertiary();

    // ---------- 双环 + 分段 + 分页 ----------
    {
        NSString *key = @"mem.main";
        const CGFloat ringH = 96, barH = 8, barGap = 8;
        const CGFloat legendRowH = 17, legendBlockH = legendRowH * 2;
        const CGFloat pagingH = 48;
        CGFloat extra = [self hoverExtraForCard:key cells:4];
        CGFloat cardH = kMGCardPad + ringH + barGap + barH + 9 + legendBlockH + 10 + pagingH
                      + kMGCardPad + extra;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentMem()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw && s) {
            CGFloat ringW = innerW / 2;
            double pressurePct = s.memory.pressurePct;
            double totalB = (double)s.memory.total;
            double usedPct = totalB ? (double)s.memory.used / totalB : 0;

            // 左：内存压力环。颜色严格跟压力等级走（苹果三色），
            // 与菜单栏压力胶囊、右下角状态标签三处完全一致。
            // 注意：环里的百分比是「联动内存 + 已压缩 占总内存」，不是苹果的压力值
            //（苹果只给 1/2/4 三档，没有百分比），所以标题写「不可回收」而不是「内存压力」。
            MGDrawRing(NSMakeRect(x0 + kMGCardPad, cy, ringW - 10, ringH), pressurePct,
                       MGPressureColor(s.memory.pressure),
                       [NSString stringWithFormat:@"%.0f%%", pressurePct * 100], @"不可回收");

            // 右：内存构成四段环（App / 联动 / 压缩 / 可用），中心显示已用百分比
            double fr[4];
            NSColor *cols[4] = {MGMemApp(), MGMemWired(), MGMemComp(), MGMemAvail()};
            fr[0] = totalB ? (double)s.memory.app / totalB : 0;
            fr[1] = totalB ? (double)s.memory.wired / totalB : 0;
            fr[2] = totalB ? (double)s.memory.compressed / totalB : 0;
            fr[3] = totalB ? (double)s.memory.available / totalB : 0;
            MGDrawSegmentedRing(NSMakeRect(x0 + kMGCardPad + ringW, cy, ringW - 10, ringH),
                                fr, cols, 4,
                                [NSString stringWithFormat:@"%.0f%%", usedPct * 100], @"内存");
        }
        cy += ringH + barGap;

        if (draw && s && s.memory.total) {
            NSRect bar = NSMakeRect(x0 + kMGCardPad, cy, innerW, barH);
            NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:bar xRadius:4 yRadius:4];
            [MGTrackFill() setFill];
            [track fill];

            [NSGraphicsContext saveGraphicsState];
            [track addClip];
            double totalB = (double)s.memory.total;
            double segs[4] = {(double)s.memory.app, (double)s.memory.wired,
                              (double)s.memory.compressed, (double)s.memory.available};
            NSColor *cols[4] = {MGMemApp(), MGMemWired(), MGMemComp(), MGMemAvail()};
            CGFloat cx = NSMinX(bar);
            for (int i = 0; i < 4; i++) {
                CGFloat w = (CGFloat)(segs[i] / totalB) * innerW;
                if (w <= 0.5) continue;
                [cols[i] setFill];
                NSRectFill(NSMakeRect(cx, NSMinY(bar), w, barH));
                cx += w;
            }
            [NSGraphicsContext restoreGraphicsState];
        }
        cy += barH + 9;

        // 图例：2×2，左列名称、右列数值（对齐参考图的四项构成）
        if (draw && s) {
            NSArray *legend = @[
                @[MGMemApp(),   @"App 内存", [NSString stringWithFormat:@"%@ GB", MGGB(s.memory.app)]],
                @[MGMemWired(), @"联动内存", [NSString stringWithFormat:@"%@ GB", MGGB(s.memory.wired)]],
                @[MGMemComp(),  @"已压缩",   [NSString stringWithFormat:@"%@ GB", MGGB(s.memory.compressed)]],
                @[MGMemAvail(), @"可用",     [NSString stringWithFormat:@"%@ GB", MGGB(s.memory.available)]],
            ];
            CGFloat colW = innerW / 2;
            for (int i = 0; i < (int)legend.count; i++) {
                int col = i % 2, row = i / 2;
                CGFloat lx = x0 + kMGCardPad + col * colW;
                CGFloat ly = cy + row * legendRowH;
                NSArray *item = legend[i];
                MGDrawDot(NSMakePoint(lx + 3, ly + 6), 3.2, item[0]);
                MGDrawText(item[1], NSMakeRect(lx + 11, ly, colW * 0.62, 13), 9.5, secondary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
                MGDrawText(item[2], NSMakeRect(lx + colW - 74, ly, 64, 13), 9.5, secondary,
                           NSFontWeightMedium, NSTextAlignmentRight, NO);
            }
        }
        cy += legendBlockH + 10;

        if (draw && s) {
            NSString *swapTitle = [NSString stringWithFormat:@"交换 %@ / %@ GB",
                                   MGGB(s.memory.swapUsed), MGGB(s.memory.swapTotal)];
            MGDrawText(swapTitle, NSMakeRect(x0 + kMGCardPad, cy, 200, 13), 9.5, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
            NSString *rate = [NSString stringWithFormat:@"读入 %.0f · 写出 %.0f 页/秒",
                              s.paging.pageInRate, s.paging.pageOutRate];
            MGDrawText(rate, NSMakeRect(x0 + cw - kMGCardPad - 200, cy, 200, 13), 9.5, tertiary,
                       NSFontWeightRegular, NSTextAlignmentRight, NO);

            double swapFrac = s.memory.swapTotal > 0
                ? (double)s.memory.swapUsed / (double)s.memory.swapTotal : 0;
            MGDrawBar(NSMakeRect(x0 + kMGCardPad, cy + 19, innerW, 5), swapFrac,
                      swapFrac > 0.6 ? MGAccentWarm() : MGAccentMem());

            NSString *total = [NSString stringWithFormat:@"已用 %@ / 共 %@ GB",
                               MGGB(s.memory.used), MGGB(s.memory.total)];
            MGDrawText(total, NSMakeRect(x0 + kMGCardPad, cy + 29, 220, 13), 9.5, secondary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
            MGDrawText(MGPressureText(s.memory.pressure),
                       NSMakeRect(x0 + cw - kMGCardPad - 80, cy + 29, 80, 13), 9.5,
                       MGPressureTextColor(s.memory.pressure), NSFontWeightSemibold,
                       NSTextAlignmentRight, NO);
        }
        cy += pagingH;

        // 悬停详情：压力等级原值、可用、交换占比、文件缓存
        if ([self isCardHovered:key] && draw && s) {
            double swapFunc = s.memory.swapTotal > 0
                ? (double)s.memory.swapUsed / (double)s.memory.swapTotal : 0;
            NSArray *cells = @[
                @[@"压力", [NSString stringWithFormat:@"%@ · 原始 %d",
                          MGPressureText(s.memory.pressure), s.memory.pressureRaw],
                  MGPressureTextColor(s.memory.pressure)],
                @[@"不可回收", [NSString stringWithFormat:@"%.0f%%", s.memory.pressurePct * 100]],
                @[@"可用", s.memory.total ? [NSString stringWithFormat:@"%@ GB",
                                    MGGB(s.memory.available)] : @"—"],
                @[@"交换占比", s.memory.swapTotal ? [NSString stringWithFormat:@"%.0f%%", swapFunc * 100] : @"—",
                  swapFunc > 0.6 ? MGAccentWarm() : MGSecondary()],
            ];
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 进程排行 ----------
    {
        NSString *key = @"mem.procs";
        NSArray<MGProcessInfo *> *procs = s.topProcesses ?: @[];
        const CGFloat titleH = 18, rowH = 27;
        CGFloat rows = procs.count;
        CGFloat extra = [self hoverExtraForCard:key cells:4];
        CGFloat cardH = kMGCardPad + titleH + rowH * rows + kMGCardPad + extra;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentMem()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            MGDrawText(@"内存占用排行", NSMakeRect(x0 + kMGCardPad, cy, 160, 14), 10.5,
                       secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
            MGDrawText(@"CPU · 驻留/足迹", NSMakeRect(x0 + cw - kMGCardPad - 130, cy, 130, 14), 10,
                       tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;

        double maxRSS = 0;
        for (MGProcessInfo *p in procs) maxRSS = MAX(maxRSS, (double)p.residentBytes);

        for (NSUInteger i = 0; i < procs.count; i++) {
            MGProcessInfo *p = procs[i];
            CGFloat ry = cy + rowH * i;
            if (!draw) continue;

            CGFloat iconSize = 16;

            // 相对占比用行背景淡色块表示（先铺底，再画图标与文字）；按驻留内存计，避免足迹虚高
            if (maxRSS > 0) {
                double f = (double)p.residentBytes / maxRSS;
                CGFloat bw = (innerW - 2) * f;
                NSRect band = NSMakeRect(x0 + kMGCardPad, ry + 2, MAX(bw, 2), rowH - 4);
                [[MGAccentMem() colorWithAlphaComponent:0.10] setFill];
                NSBezierPath *mp = [NSBezierPath bezierPathWithRoundedRect:band xRadius:5 yRadius:5];
                [mp fill];
            }

            NSRect iconRect = NSMakeRect(x0 + kMGCardPad, ry + 4, iconSize, iconSize);
            if (p.icon) {
                [p.icon drawInRect:iconRect fromRect:NSZeroRect
                         operation:NSCompositingOperationSourceOver fraction:1.0];
            } else {
                NSBezierPath *ph = [NSBezierPath bezierPathWithRoundedRect:iconRect
                                                                  xRadius:4 yRadius:4];
                [MGTrackFill() setFill];
                [ph fill];
                NSString *initial = p.name.length ? [p.name substringToIndex:1] : @"?";
                MGDrawText(initial, NSMakeRect(NSMinX(iconRect), ry + 5, iconSize, 12), 8.5,
                           tertiary, NSFontWeightMedium, NSTextAlignmentCenter, NO);
            }

            CGFloat nameX = NSMaxX(iconRect) + 8;
            CGFloat cpuW = 38, rssW = 50, footW = 50;
            CGFloat nameW = innerW - iconSize - 8 - cpuW - rssW - footW - 12;
            MGDrawText(p.name, NSMakeRect(nameX, ry + 5, nameW, 15), 11,
                       [NSColor labelColor], NSFontWeightRegular, NSTextAlignmentLeft, NO);

            // CPU 占比（多核可 >100%）
            if (p.cpuPercent > 0.05) {
                NSString *cpu = p.cpuPercent < 10
                    ? [NSString stringWithFormat:@"%.1f%%", p.cpuPercent]
                    : [NSString stringWithFormat:@"%.0f%%", p.cpuPercent];
                MGDrawText(cpu, NSMakeRect(x0 + cw - kMGCardPad - footW - rssW - cpuW, ry + 5, cpuW - 6, 15),
                           10, p.cpuPercent >= 50 ? MGAccentWarm() : tertiary,
                           NSFontWeightMedium, NSTextAlignmentRight, YES);
            }

            // 驻留内存（RSS，真实在物理内存中的部分，主显）
            MGDrawText(MGBytesShort((double)p.residentBytes),
                       NSMakeRect(x0 + cw - kMGCardPad - footW - rssW, ry + 5, rssW, 15), 11,
                       secondary, NSFontWeightMedium, NSTextAlignmentRight, YES);
            // 物理足迹（含框架共享映射，次要小字对照）
            MGDrawText(MGBytesShort((double)p.footprint),
                       NSMakeRect(x0 + cw - kMGCardPad - footW, ry + 6, footW, 13), 9.5,
                       tertiary, NSFontWeightRegular, NSTextAlignmentRight, YES);

        }
        cy += rowH * rows;

        // 悬停详情：上榜进程合计、最大内存、最吃 CPU 的进程
        if ([self isCardHovered:key] && draw && s) {
            double sum = 0;
            MGProcessInfo *maxMem = nil;
            for (MGProcessInfo *p in procs) {
                sum += (double)p.residentBytes;
                if (!maxMem || p.residentBytes > maxMem.residentBytes) maxMem = p;
            }
            MGProcessInfo *hot = s.busiestProcess;
            // 半列宽度放不下「进程名 + 数值」，这里只给数值，名字看上面的榜单
            NSArray *cells = @[
                @[@"驻留合计", procs.count ? MGBytesShort(sum) : @"—"],
                @[@"进程总数", [NSString stringWithFormat:@"%d", s.processCount]],
                @[@"最大驻留", maxMem ? MGBytesShort((double)maxMem.residentBytes) : @"—"],
                @[@"最忙 CPU", hot ? [NSString stringWithFormat:@"%.0f%%", hot.cpuPercent] : @"—",
                  hot ? MGAccentWarm() : tertiary],
            ];
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH + kMGGap;
    }

    return y;
}

#pragma mark - 页：电池

- (CGFloat)layoutBatteryAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                         s:(MGSnapshot *)s draw:(BOOL)draw {
    NSColor *primary   = [NSColor labelColor];
    NSColor *secondary = MGSecondary();
    NSColor *tertiary  = MGTertiary();

    if (!s.hasBattery) {
        const CGFloat cardH = 72;
        CGFloat cardTop = y;
        if (draw) {
            MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
            MGDrawText(@"这台机器没有电池", NSMakeRect(x0, cardTop + 26, cw, 18), 11,
                       secondary, NSFontWeightRegular, NSTextAlignmentCenter, NO);
        }
        return cardTop + cardH;
    }

    // ---------- 双环：电量 + 健康 ----------
    {
        NSString *key = @"bat.rings";
        const CGFloat ringH = 96;
        CGFloat extra = [self hoverExtraForCard:key cells:6];
        CGFloat cardH = kMGCardPad + ringH + kMGCardPad + extra;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentBatt()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            CGFloat ringW = innerW / 2;
            NSColor *battColor = s.battery.charging ? MGAccentBatt()
                               : (s.battery.percent <= 20 ? MGAccentDanger() : MGAccentBatt());
            MGDrawRing(NSMakeRect(x0 + kMGCardPad, cy, ringW - 10, ringH),
                       s.battery.percent / 100.0, battColor,
                       [NSString stringWithFormat:@"%d%%", s.battery.percent], @"系统电量");
            double health = isnan(s.battery.healthPercent) ? 0 : s.battery.healthPercent / 100.0;
            MGDrawRing(NSMakeRect(x0 + kMGCardPad + ringW, cy, ringW - 10, ringH),
                       MIN(1.0, health), MGAccentViolet(),
                       isnan(s.battery.healthPercent) ? @"—"
                           : [NSString stringWithFormat:@"%.0f%%", s.battery.healthPercent],
                       @"健康度");
        }

        // 悬停详情：系统/硬件双电量、温度、循环、预计剩余/充满时间、供电状态
        if ([self isCardHovered:key] && draw) {
            NSString *remain = @"—";
            if (s.battery.charging) {
                if (s.battery.minutesToFull > 0)
                    remain = [NSString stringWithFormat:@"%d 分充满", s.battery.minutesToFull];
            } else if (s.battery.minutesRemaining > 0) {
                remain = [NSString stringWithFormat:@"%d 时 %d 分",
                          s.battery.minutesRemaining / 60, s.battery.minutesRemaining % 60];
            }
            NSString *state = s.battery.charging ? @"充电中"
                            : (s.battery.fullyCharged ? @"已充满"
                            : (s.battery.external ? @"已接电源" : @"使用电池"));
            NSArray *cells = @[
                @[@"系统电量", [NSString stringWithFormat:@"%d%%", s.battery.percent]],
                @[@"硬件电量", isnan(s.battery.hardwarePercent) ? @"—"
                    : [NSString stringWithFormat:@"%.0f%%", s.battery.hardwarePercent]],
                @[@"电池温度", isnan(s.battery.temperatureC) ? @"—"
                    : [NSString stringWithFormat:@"%.1f°C", s.battery.temperatureC],
                  isnan(s.battery.temperatureC) ? tertiary : MGTempColor(s.battery.temperatureC)],
                @[@"循环", [NSString stringWithFormat:@"%d 次", s.battery.cycleCount]],
                @[@"剩余", remain],
                @[@"状态", state, s.battery.charging ? MGAccentBatt() : secondary],
            ];
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 充电功率 ----------
    {
        NSString *key = @"bat.power";
        const CGFloat titleH = 18, bigH = 30, barH = 6, busyGap = 6, busyH = 17;
        CGFloat extra = [self hoverExtraForCard:key cells:4];
        CGFloat cardH = kMGCardPad + titleH + bigH + 8 + barH + busyGap + busyH + kMGCardPad + extra;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentPower()];
        CGFloat cy = cardTop + kMGCardPad;

        // 三态取值：真正充电用电池净功率；已接电源但未充电用适配器输入；用电池用放电功率。
        // 旧实现只做 V×A，Apple Silicon 上 Amperage 恒为 0，所以永远显示 0.00W。
        BOOL charging = s.battery.charging;
        BOOL onAC = s.battery.external;
        double heroW = NAN;
        NSString *cardTitle = @"充电功率";
        if (charging && !isnan(s.battery.chargeW) && s.battery.chargeW > 0.05) {
            heroW = s.battery.chargeW;                       // 真实充入电池的功率
        } else if (onAC && !isnan(s.battery.inputW) && s.battery.inputW > 0.05) {
            heroW = s.battery.inputW;                        // 已接电源未充电：适配器实际输入
            cardTitle = @"适配器输入";
        } else if (!onAC && !isnan(s.battery.chargeW)) {
            heroW = fabs(s.battery.chargeW);                 // 用电池：放电功率
            cardTitle = @"电池放电";
        } else if (!isnan(s.battery.watts)) {
            heroW = fabs(s.battery.watts);                   // 最后兜底 V×A
        }

        if (draw) {
            MGDrawText(cardTitle, NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5,
                       secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
            NSString *state = MGPowerStateText(s);
            MGDrawText(state, NSMakeRect(x0 + cw - kMGCardPad - 120, cy, 120, 14), 10,
                       charging ? MGAccentBatt() : tertiary,
                       NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;

        if (draw) {
            NSColor *bolt = charging ? MGAccentBatt()
                          : (onAC ? MGAccentWarm() : MGAccentPower());
            MGDrawDot(NSMakePoint(x0 + kMGCardPad + 4, cy + 12), 4, bolt);
            NSString *big = [NSString stringWithFormat:@"%@", MGWatts(heroW)];
            MGDrawText(big, NSMakeRect(x0 + kMGCardPad + 14, cy, 160, bigH), 26, primary,
                       NSFontWeightSemibold, NSTextAlignmentLeft, YES);
            CGFloat w = MGTextWidth(big, 26, NSFontWeightSemibold, YES);
            MGDrawText(@"W", NSMakeRect(x0 + kMGCardPad + 16 + w, cy + 12, 20, 15), 11,
                       secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);

            NSString *rated = s.adapterWatts > 0
                ? [NSString stringWithFormat:@"适配器 %d W", s.adapterWatts] : @"";
            if (rated.length) {
                MGDrawText(rated, NSMakeRect(x0 + cw - kMGCardPad - 140, cy + 8, 140, 15), 10.5,
                           tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
            }
        }
        cy += bigH + 8;

        if (draw) {
            double frac = 0;
            if (s.adapterWatts > 0 && !isnan(s.power.wallW))
                frac = s.power.wallW / (double)s.adapterWatts;
            MGDrawBar(NSMakeRect(x0 + kMGCardPad, cy, innerW, barH), frac,
                      charging ? MGAccentBatt() : MGAccentPower());
        }
        cy += barH + busyGap;

        // 系统不开放「每进程能耗」（需要用 root 跑 powermetrics），
        // 这里用 CPU 占用最高的进程作为功耗代理，并在文案里说清楚。
        if (draw && s.busiestProcess) {
            MGProcessInfo *hot = s.busiestProcess;
            {
                MGDrawText(@"高负载应用", NSMakeRect(x0 + kMGCardPad, cy + 1, 100, 13), 9.5,
                           tertiary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
                NSString *line = [NSString stringWithFormat:@"%@  %.0f%% CPU",
                                  hot.name, hot.cpuPercent];
                MGDrawText(line, NSMakeRect(x0 + cw - kMGCardPad - 220, cy + 1, 220, 13), 9.5,
                           secondary, NSFontWeightMedium, NSTextAlignmentRight, NO);
            }
        }
        cy += busyH;

        // 悬停详情：输入/电池/系统/损耗四段的实际瓦数
        if ([self isCardHovered:key] && draw) {
            double inW = s.power.wallW;
            double netBatt = s.battery.chargeW;
            double sysW = s.power.systemLoadW;
            double loss = (!isnan(inW) && !isnan(sysW))
                ? inW - sysW - MAX(0.0, isnan(netBatt) ? 0 : netBatt) : NAN;
            if (!isnan(loss) && loss < 0) loss = 0;
            NSArray *cells = @[
                @[@"适配器输入", isnan(inW) ? @"—" : [NSString stringWithFormat:@"%@ W", MGWatts(inW)]],
                @[@"电池净", isnan(netBatt) ? @"—"
                    : [NSString stringWithFormat:@"%+.2f W", netBatt],
                  (!isnan(netBatt) && netBatt > 0.05) ? MGAccentBatt() : secondary],
                @[@"系统负载", isnan(sysW) ? @"—" : [NSString stringWithFormat:@"%@ W", MGWatts(sysW)]],
                @[@"其余损耗", isnan(loss) ? @"—" : [NSString stringWithFormat:@"%@ W", MGWatts(loss)]],
            ];
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 容量 ----------
    {
        NSString *key = @"bat.cap";
        const CGFloat titleH = 18, rowH = 21, barRowH = 36;
        CGFloat extra = [self hoverExtraForCard:key cells:6];
        CGFloat cardH = kMGCardPad + titleH + rowH * 5 + barRowH + kMGCardPad + extra;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentBatt()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            MGDrawText(@"容量", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            MGDrawText(!isnan(s.battery.healthPercent)
                       ? [NSString stringWithFormat:@"健康 %.0f%%", s.battery.healthPercent]
                       : @"", NSMakeRect(x0 + cw - kMGCardPad - 120, cy, 120, 14), 10, tertiary,
                       NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;

        NSArray *rows = @[
            @[@"系统电量", [NSString stringWithFormat:@"%d%%", s.battery.percent]],
            @[@"硬件电量", isnan(s.battery.hardwarePercent) ? @"—"
                : [NSString stringWithFormat:@"%.0f%% · %d mAh",
                   s.battery.hardwarePercent, s.battery.currentCapacity]],
            @[@"设计容量", [NSString stringWithFormat:@"%d mAh", s.battery.designCapacity]],
            @[@"最大容量", [NSString stringWithFormat:@"%d mAh", s.battery.rawMaxCapacity]],
            @[@"macOS 容量", s.battery.nominalCapacity > 0
                ? [NSString stringWithFormat:@"%d mAh", s.battery.nominalCapacity] : @"—"],
        ];
        for (NSUInteger i = 0; i < rows.count; i++) {
            CGFloat ry = cy + rowH * i;
            if (!draw) continue;
            MGDrawText(rows[i][0], NSMakeRect(x0 + kMGCardPad, ry + 3, 160, 14), 10, secondary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
            MGDrawText(rows[i][1], NSMakeRect(x0 + cw - kMGCardPad - 160, ry + 3, 160, 14), 11,
                       primary, NSFontWeightMedium, NSTextAlignmentRight, YES);
        }
        cy += rowH * 5;

        // 循环次数 + 占用设计寿命的比例
        if (draw) {
            NSString *cycles = [NSString stringWithFormat:@"循环 %d 次", s.battery.cycleCount];
            NSString *cap = s.battery.designCycleCount > 0
                ? [NSString stringWithFormat:@"/ %d", s.battery.designCycleCount] : @"";
            MGDrawText(cycles, NSMakeRect(x0 + kMGCardPad, cy, 160, 14), 10, secondary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
            MGDrawText(cap, NSMakeRect(x0 + cw - kMGCardPad - 60, cy, 60, 14), 9.5, tertiary,
                       NSFontWeightRegular, NSTextAlignmentRight, YES);

            double frac = s.battery.designCycleCount > 0
                ? (double)s.battery.cycleCount / s.battery.designCycleCount : 0;
            MGDrawBar(NSMakeRect(x0 + kMGCardPad, cy + 15, innerW, 4), frac,
                      frac > 0.8 ? MGAccentWarm() : MGAccentBatt());
            MGDrawText(@"系统口径 = 系统设置显示值；raw 为电芯实时估算，略有差异正常",
                       NSMakeRect(x0 + kMGCardPad, cy + 23, innerW, 12), 9, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
        }
        cy += barRowH;

        // 悬停详情：把三种口径并排摊开，标注推荐值，差异自己看得见
        if ([self isCardHovered:key] && draw) {
            double health = s.battery.healthPercent;
            double rawRatio = (s.battery.designCapacity > 0)
                ? (double)s.battery.rawMaxCapacity / s.battery.designCapacity * 100.0 : NAN;
            double nominalRatio = (s.battery.designCapacity > 0 && s.battery.nominalCapacity > 0)
                ? (double)s.battery.nominalCapacity / s.battery.designCapacity * 100.0 : NAN;
            double cycleUse = s.battery.designCycleCount > 0
                ? (double)s.battery.cycleCount / s.battery.designCycleCount * 100.0 : NAN;
            NSArray *cells = @[
                @[@"系统健康度", isnan(health) ? @"—" : [NSString stringWithFormat:@"%.0f%%", health],
                  isnan(health) ? tertiary : (health < 80 ? MGAccentWarm() : MGAccentBatt())],
                @[@"raw 实测比", isnan(rawRatio) ? @"—" : [NSString stringWithFormat:@"%.0f%%", rawRatio]],
                @[@"macOS 比", isnan(nominalRatio) ? @"—" : [NSString stringWithFormat:@"%.0f%%", nominalRatio]],
                @[@"硬件电量", isnan(s.battery.hardwarePercent) ? @"—"
                    : [NSString stringWithFormat:@"%.0f%%", s.battery.hardwarePercent]],
                @[@"寿命消耗", isnan(cycleUse) ? @"—" : [NSString stringWithFormat:@"%.0f%%", cycleUse],
                  (!isnan(cycleUse) && cycleUse > 80) ? MGAccentWarm() : secondary],
                @[@"当前容量", s.battery.currentCapacity > 0
                    ? [NSString stringWithFormat:@"%d mAh", s.battery.currentCapacity] : @"—"],
            ];
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 电气 ----------
    {
        NSString *key = @"bat.elec";
        const CGFloat titleH = 18, rowH = 30;
        const int rows = 4;
        CGFloat extra = [self hoverExtraForCard:key cells:4];
        CGFloat cardH = kMGCardPad + titleH + rowH * rows + kMGCardPad + extra;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentWarm()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            MGDrawText(@"电池电气", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            MGDrawText(MGPowerStateText(s),
                       NSMakeRect(x0 + cw - kMGCardPad - 150, cy, 150, 14), 9.5,
                       s.battery.external ? MGAccentBatt() : tertiary,
                       NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;

        NSString *serial = s.batterySerial.length > 8
            ? [NSString stringWithFormat:@"…%@", [s.batterySerial substringFromIndex:s.batterySerial.length - 8]]
            : (s.batterySerial ?: @"—");

        NSArray *pairs = @[
            @[@"电流", [NSString stringWithFormat:@"%.2f A", s.battery.amperage]],
            @[@"电压", [NSString stringWithFormat:@"%.2f V", s.battery.voltage]],
            @[@"电池功率", isnan(s.battery.chargeW) ? @"—"
                : [NSString stringWithFormat:@"%+.2f W", s.battery.chargeW]],
            @[@"系统负载", isnan(s.power.systemLoadW) ? @"—"
                : [NSString stringWithFormat:@"%.2f W", s.power.systemLoadW]],
            @[@"充满时间", s.battery.minutesToFull > 0
                ? [NSString stringWithFormat:@"%d 分", s.battery.minutesToFull]
                : (s.battery.charging ? @"计算中" : @"—")],
            @[@"序列号", serial],
            @[@"低电量模式", s.lowPowerMode ? @"开" : @"关"],
        ];
        CGFloat colW = innerW / 2;
        for (NSUInteger i = 0; i < pairs.count; i++) {
            int col = (int)(i % 2), row = (int)(i / 2);
            CGFloat px = x0 + kMGCardPad + colW * col;
            CGFloat py = cy + rowH * row;
            if (!draw) continue;
            MGDrawText(pairs[i][0], NSMakeRect(px, py + 2, colW - 60, 13), 9.5, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
            MGDrawText(pairs[i][1], NSMakeRect(px, py + 15, colW - 14, 14), 11.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, YES);
        }
        cy += rowH * rows;

        // 悬停详情：完整序列号、设计循环、当前/设计容量
        if ([self isCardHovered:key] && draw) {
            NSArray *cells = @[
                @[@"序列号", s.batterySerial.length ? s.batterySerial : @"—"],
                @[@"温度", isnan(s.battery.temperatureC) ? @"—"
                    : [NSString stringWithFormat:@"%.1f°C", s.battery.temperatureC],
                  isnan(s.battery.temperatureC) ? tertiary : MGTempColor(s.battery.temperatureC)],
                @[@"当前容量", s.battery.currentCapacity > 0
                    ? [NSString stringWithFormat:@"%d mAh", s.battery.currentCapacity] : @"—"],
                @[@"设计循环", s.battery.designCycleCount > 0
                    ? [NSString stringWithFormat:@"%d 次", s.battery.designCycleCount] : @"—"],
            ];
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 适配器 ----------
    {
        NSString *key = @"bat.adapter";
        const CGFloat titleH = 18, rowH = 30;
        const int rows = 3;
        CGFloat extra = [self hoverExtraForCard:key cells:4];
        CGFloat cardH = kMGCardPad + titleH + rowH * rows + kMGCardPad + extra;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentPower()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            MGDrawText(@"适配器", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            MGDrawText(MGPowerStateText(s),
                       NSMakeRect(x0 + cw - kMGCardPad - 150, cy, 150, 14), 9.5,
                       s.power.onAC ? MGAccentBatt() : tertiary,
                       NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;

        NSArray *pairs = @[
            @[@"电压", isnan(s.power.adapterV) ? @"—"
                : [NSString stringWithFormat:@"%.2f V", s.power.adapterV]],
            @[@"电流", isnan(s.power.adapterA) ? @"—"
                : [NSString stringWithFormat:@"%.2f A", s.power.adapterA]],
            @[@"输入功率", isnan(s.power.wallW) ? @"—"
                : [NSString stringWithFormat:@"%.2f W", s.power.wallW]],
            @[@"额定功率", s.adapterWatts > 0
                ? [NSString stringWithFormat:@"%d W", s.adapterWatts] : @"—"],
            @[@"PD 上限", s.adapterMaxWatts > 0
                ? [NSString stringWithFormat:@"%d W", s.adapterMaxWatts] : @"—"],
            @[@"类型", s.adapterDesc.length ? s.adapterDesc : @"—"],
        ];
        CGFloat colW = innerW / 2;
        for (NSUInteger i = 0; i < pairs.count; i++) {
            int col = (int)(i % 2), row = (int)(i / 2);
            CGFloat px = x0 + kMGCardPad + colW * col;
            CGFloat py = cy + rowH * row;
            if (!draw) continue;
            MGDrawText(pairs[i][0], NSMakeRect(px, py + 2, colW - 60, 13), 9.5, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
            MGDrawText(pairs[i][1], NSMakeRect(px, py + 15, colW - 14, 14), 11.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, YES);
        }
        cy += rowH * rows;

        // 悬停详情：相对额定与 PD 上限各自的负载率/余量
        if ([self isCardHovered:key] && draw) {
            double load = NAN, spare = NAN, pdLoad = NAN, pdSpare = NAN;
            if (s.adapterWatts > 0 && !isnan(s.power.wallW)) {
                load = s.power.wallW / s.adapterWatts;
                spare = MAX(0.0, s.adapterWatts - s.power.wallW);
            }
            int cap = MAX(s.adapterWatts, s.adapterMaxWatts);
            if (cap > 0 && !isnan(s.power.wallW)) {
                pdLoad = s.power.wallW / cap;
                pdSpare = MAX(0.0, cap - s.power.wallW);
            }
            NSArray *cells = @[
                @[@"额定负载", isnan(load) ? @"—" : [NSString stringWithFormat:@"%.0f%%", load * 100],
                  (!isnan(load) && load > 0.85) ? MGAccentWarm() : secondary],
                @[@"额定余量", isnan(spare) ? @"—" : [NSString stringWithFormat:@"%.0f W", spare]],
                @[@"PD 负载", isnan(pdLoad) ? @"—" : [NSString stringWithFormat:@"%.0f%%", pdLoad * 100]],
                @[@"PD 余量", isnan(pdSpare) ? @"—" : [NSString stringWithFormat:@"%.0f W", pdSpare]],
            ];
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH;
    }

    return y;
}

#pragma mark - 页：I/O

- (CGFloat)layoutIOAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                    s:(MGSnapshot *)s draw:(BOOL)draw {
    NSColor *secondary = MGSecondary();
    NSColor *tertiary  = MGTertiary();

    for (int which = 0; which < 2; which++) {
        BOOL isNet = (which == 0);
        NSString *key = isNet ? @"io.net" : @"io.disk";
        const CGFloat titleH = 18, bigH = 24, sparkH = 34, infoH = 18, ssidH = 16;
        CGFloat extra = [self hoverExtraForCard:key cells:4];
        CGFloat cardH = kMGCardPad + titleH + bigH + 6 + sparkH + (isNet ? infoH + ssidH : 0)
                      + kMGCardPad + extra;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH)
                      tint:isNet ? MGAccentPower() : MGAccentMem()];
        CGFloat cy = cardTop + kMGCardPad;

        NSString *title = isNet ? @"网络" : @"磁盘";

        if (draw) {
            MGDrawText(title, NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            if (s) {
                NSString *tot = isNet
                    ? [NSString stringWithFormat:@"累计 ↓ %@  ↑ %@",
                       MGBytesShort(s.net.downTotal), MGBytesShort(s.net.upTotal)]
                    : [NSString stringWithFormat:@"累计 读 %@  写 %@",
                       MGBytesShort(s.disk.readTotal), MGBytesShort(s.disk.writeTotal)];
                MGDrawText(tot, NSMakeRect(x0 + cw - kMGCardPad - 220, cy, 220, 14), 9.5,
                           tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
            }
        }
        cy += titleH;

        double aRate = 0, bRate = 0;
        NSColor *aColor = isNet ? MGAccentPower() : MGAccentMem();
        NSColor *bColor = isNet ? MGAccentViolet() : MGAccentWarm();
        NSString *aLabel = isNet ? @"下载" : @"读取";
        NSString *bLabel = isNet ? @"上传" : @"写入";
        if (s) {
            aRate = isNet ? s.net.downBps : s.disk.readBps;
            bRate = isNet ? s.net.upBps : s.disk.writeBps;
        }

        if (draw) {
            CGFloat halves = innerW / 2;
            CGFloat gap = 14;
            CGFloat w = halves - gap / 2;

            MGDrawDot(NSMakePoint(x0 + kMGCardPad + 3, cy + 8), 3, aColor);
            MGDrawText(aLabel, NSMakeRect(x0 + kMGCardPad + 10, cy + 1, 60, 13), 9.5,
                       tertiary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
            MGDrawText(MGRate(aRate), NSMakeRect(x0 + kMGCardPad + 40, cy - 2, w - 40, 20), 14,
                       [NSColor labelColor], NSFontWeightSemibold, NSTextAlignmentRight, YES);

            CGFloat x2 = x0 + kMGCardPad + halves + gap / 2;
            MGDrawDot(NSMakePoint(x2 + 3, cy + 8), 3, bColor);
            MGDrawText(bLabel, NSMakeRect(x2 + 10, cy + 1, 60, 13), 9.5, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
            MGDrawText(MGRate(bRate), NSMakeRect(x2 + 40, cy - 2, w - 40, 20), 14,
                       [NSColor labelColor], NSFontWeightSemibold, NSTextAlignmentRight, YES);
        }
        cy += bigH + 6;

        if (draw) {
            CGFloat halves = innerW / 2;
            CGFloat gap = 12;
            CGFloat w = halves - gap / 2;
            NSArray *aHist = isNet ? self.netDownHistory : self.diskReadHistory;
            NSArray *bHist = isNet ? self.netUpHistory : self.diskWriteHistory;
            MGDrawSparkline(aHist, NSMakeRect(x0 + kMGCardPad, cy, w, sparkH), aColor);
            MGDrawSparkline(bHist, NSMakeRect(x0 + kMGCardPad + halves + gap / 2, cy, w, sparkH),
                            bColor);
        }
        cy += sparkH;

        // 网络额外一行：本地 IP / 公网 IP / 延迟
        if (isNet && draw && s) {
            CGFloat lx = x0 + kMGCardPad;
            MGDrawText(@"本地", NSMakeRect(lx, cy + 2, 30, 12), 9, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
            NSString *local = s.localIP.length ? s.localIP : @"—";
            MGDrawText(local, NSMakeRect(lx + 26, cy + 1, 120, 13), 9.5, secondary,
                       NSFontWeightRegular, NSTextAlignmentLeft, YES);
            lx += 26 + 120;

            MGDrawText(@"公网", NSMakeRect(lx, cy + 2, 30, 12), 9, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
            MGDrawCountryBadge(s.publicIPCountry, NSMakePoint(lx + 26, cy));
            NSString *pub = s.publicIP.length ? s.publicIP : @"获取中…";
            MGDrawText(pub, NSMakeRect(lx + 50, cy + 1, 96, 13), 9.5, secondary,
                       NSFontWeightRegular, NSTextAlignmentLeft, YES);

            NSString *ping = isnan(s.pingMs) ? @"—"
                : [NSString stringWithFormat:@"%.1f ms", s.pingMs];
            MGDrawText(ping, NSMakeRect(x0 + cw - kMGCardPad - 60, cy + 1, 60, 13), 9.5,
                       isnan(s.pingMs) ? tertiary : MGAccentBatt(),
                       NSFontWeightMedium, NSTextAlignmentRight, YES);
        }
        if (draw && isNet) cy += infoH;

        // Wi-Fi 名称：CoreWLAN 读不到时明确显示「—」，不猜、不显示假 SSID
        if (isNet && draw && s) {
            NSString *ssid = s.wifiSSID.length ? s.wifiSSID : @"—";
            MGDrawText(@"Wi-Fi", NSMakeRect(x0 + kMGCardPad, cy + 2, 34, 12), 9, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
            MGDrawText(ssid, NSMakeRect(x0 + kMGCardPad + 34, cy + 1, innerW - 100, 13), 9.5,
                       s.wifiSSID.length ? secondary : tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, YES);
        }
        if (draw && isNet) cy += ssidH;

        // 悬停详情：网络看延迟/丢包与历史峰值；磁盘看均值/峰值速率
        if ([self isCardHovered:key] && draw && s) {
            NSArray<NSNumber *> *aHist = isNet ? self.netDownHistory : self.diskReadHistory;
            NSArray<NSNumber *> *bHist = isNet ? self.netUpHistory : self.diskWriteHistory;
            double aPeak = 0, bPeak = 0, aSum = 0, bSum = 0;
            for (NSNumber *v in aHist) { double d = v.doubleValue; aSum += d; if (d > aPeak) aPeak = d; }
            for (NSNumber *v in bHist) { double d = v.doubleValue; bSum += d; if (d > bPeak) bPeak = d; }
            double aAvg = aHist.count ? aSum / aHist.count : 0;
            double bAvg = bHist.count ? bSum / bHist.count : 0;

            NSArray *cells;
            if (isNet) {
                cells = @[
                    @[@"延迟", isnan(s.pingMs) ? @"—" : [NSString stringWithFormat:@"%.1f ms", s.pingMs],
                      isnan(s.pingMs) ? tertiary : MGAccentBatt()],
                    @[@"丢包", [NSString stringWithFormat:@"%.0f%%", s.pingLoss * 100],
                      s.pingLoss > 0.01 ? MGAccentDanger() : tertiary],
                    @[@"峰值 ↓", MGRate(aPeak)],
                    @[@"峰值 ↑", MGRate(bPeak)],
                ];
            } else {
                cells = @[
                    @[@"均值 读", MGRate(aAvg)],
                    @[@"均值 写", MGRate(bAvg)],
                    @[@"峰值 读", MGRate(aPeak)],
                    @[@"峰值 写", MGRate(bPeak)],
                ];
            }
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 存储（多卷） ----------
    {
        NSMutableArray<MGVolumeInfo *> *volumes = [(s.volumes ?: @[]) mutableCopy];
        if (!volumes.count && s.diskTotal) {
            MGVolumeInfo *fallback = [[MGVolumeInfo alloc] init];
            fallback.name = @"系统盘";
            fallback.totalBytes = s.diskTotal;
            fallback.freeBytes = s.diskFree;
            [volumes addObject:fallback];
        }

        const CGFloat titleH = 18, rowH = 38;
        CGFloat extra = [self hoverExtraForCard:@"io.storage" cells:4];
        CGFloat cardH = kMGCardPad + titleH + rowH * MAX((CGFloat)1, (CGFloat)volumes.count)
                      + kMGCardPad + extra;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:@"io.storage" rect:NSMakeRect(x0, cardTop, cw, cardH)
                      tint:MGAccentMem()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            MGDrawText(@"存储", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            MGDrawText([NSString stringWithFormat:@"%lu 个卷", (unsigned long)volumes.count],
                       NSMakeRect(x0 + cw - kMGCardPad - 120, cy, 120, 14), 9.5,
                       tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;

        if (!volumes.count && draw) {
            MGDrawText(@"未读到挂载卷", NSMakeRect(x0 + kMGCardPad, cy + 8, innerW, 15), 10,
                       tertiary, NSFontWeightRegular, NSTextAlignmentCenter, NO);
        }

        for (NSUInteger i = 0; i < volumes.count; i++) {
            MGVolumeInfo *v = volumes[i];
            CGFloat ry = cy + rowH * i;
            if (!draw) continue;

            double freeGB = v.freeBytes / 1073741824.0;
            double totalGB = v.totalBytes / 1073741824.0;
            double usedFrac = totalGB > 0 ? 1.0 - (double)v.freeBytes / (double)v.totalBytes : 0;

            MGDrawText(v.name, NSMakeRect(x0 + kMGCardPad, ry, 130, 15), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, YES);
            MGDrawText([NSString stringWithFormat:@"%.1f GB 可用 / %.0f GB", freeGB, totalGB],
                       NSMakeRect(x0 + cw - kMGCardPad - 180, ry, 180, 15), 10,
                       [NSColor labelColor], NSFontWeightMedium, NSTextAlignmentRight, YES);
            MGDrawBar(NSMakeRect(x0 + kMGCardPad, ry + 20, innerW, 4), usedFrac,
                      usedFrac > 0.9 ? MGAccentDanger() : MGAccentMem());
        }
        cy += rowH * MAX((CGFloat)1, (CGFloat)volumes.count);

        if ([self isCardHovered:@"io.storage"] && draw && volumes.count) {
            uint64_t freeSum = 0, totalSum = 0;
            MGVolumeInfo *fullest = volumes[0];
            double fullestFrac = 0;
            for (MGVolumeInfo *v in volumes) {
                freeSum += v.freeBytes;
                totalSum += v.totalBytes;
                double u = v.totalBytes ? 1.0 - (double)v.freeBytes / (double)v.totalBytes : 0;
                if (u > fullestFrac) { fullestFrac = u; fullest = v; }
            }
            NSArray *cells = @[
                @[@"卷数", [NSString stringWithFormat:@"%lu", (unsigned long)volumes.count]],
                @[@"总可用", MGBytesShort((double)freeSum)],
                @[@"总容量", MGBytesShort((double)totalSum)],
                @[@"最满", [NSString stringWithFormat:@"%@ %.0f%%", fullest.name, fullestFrac * 100]],
            ];
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH + kMGGap;
    }

    return y;
}

#pragma mark - 页：传感器

- (CGFloat)layoutSensorsAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                         s:(MGSnapshot *)s draw:(BOOL)draw {
    NSColor *secondary = MGSecondary();
    NSColor *tertiary = MGTertiary();

    // ---------- 温度分组 ----------
    {
        struct { const char *name; int idx; } groups[] = {
            {"CPU-P", 0}, {"CPU-E", 1}, {"GPU", 2}, {"电池", 3},
            {"SSD", 4}, {"内存", 5}, {"无线", 6},
        };
        const int rowCount = 7;
        const CGFloat titleH = 18, rowH = 27;
        NSString *key = @"sen.temp";
        CGFloat extra = [self hoverExtraForCard:key cells:4];
        CGFloat cardH = kMGCardPad + titleH + rowH * rowCount + kMGCardPad + extra;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentWarm()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            MGDrawText(@"温度传感器", NSMakeRect(x0 + kMGCardPad, cy, 160, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            MGDrawText(@"最低—最高 · 圆点为均值", NSMakeRect(x0 + cw - kMGCardPad - 200, cy, 200, 14),
                       9.5, tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;

        // 收集全部分组温度区间，条形量程按实测自适应（不再写死 25–100°C）
        double sMin = NAN, sMax = NAN; BOOL hasSensor = NO;
        for (int i = 0; i < rowCount; i++) {
            MGTempStat st = s.tempStats.group[groups[i].idx];
            if (st.count > 0 && !isnan(st.min)) {
                hasSensor = YES;
                sMin = isnan(sMin) ? st.min : MIN(sMin, st.min);
                sMax = isnan(sMax) ? st.max : MAX(sMax, st.max);
            }
        }
        double tLo = 25.0, tHi = 100.0;
        MGTempAutoRange(sMin, sMax, hasSensor, &tLo, &tHi);

        for (int i = 0; i < rowCount; i++) {
            MGTempStat st = s.tempStats.group[groups[i].idx];
            CGFloat ry = cy + rowH * i;
            if (!draw) continue;

            MGDrawText([NSString stringWithUTF8String:groups[i].name],
                       NSMakeRect(x0 + kMGCardPad, ry + 6, 56, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);

            if (st.count == 0 || isnan(st.avg)) {
                MGDrawText(@"—", NSMakeRect(x0 + kMGCardPad + 58, ry + 6, 40, 14), 9.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
                continue;
            }

            MGDrawText([NSString stringWithFormat:@"%d", st.count],
                       NSMakeRect(x0 + kMGCardPad + 58, ry + 7, 24, 13), 9, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, YES);

            CGFloat barX = x0 + kMGCardPad + 86;
            CGFloat barW = innerW - 86 - 62;
            NSRect track = NSMakeRect(barX, ry + 11, barW, 4);
            NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:track xRadius:2 yRadius:2];
            [MGTrackFill() setFill];
            [tp fill];

            double nMin = MAX(0.0, MIN(1.0, (st.min - tLo) / (tHi - tLo)));
            double nMax = MAX(0.0, MIN(1.0, (st.max - tLo) / (tHi - tLo)));
            double nAvg = MAX(0.0, MIN(1.0, (st.avg - tLo) / (tHi - tLo)));
            NSColor *c = MGTempColor(st.avg);

            [NSGraphicsContext saveGraphicsState];
            [tp addClip];
            CGFloat x1 = barX + barW * nMin;
            CGFloat x2 = barX + barW * nMax;
            [[c colorWithAlphaComponent:0.42] setFill];
            NSRectFill(NSMakeRect(x1, NSMinY(track), MAX(2.0, x2 - x1), 4));
            [NSGraphicsContext restoreGraphicsState];

            MGDrawDot(NSMakePoint(barX + barW * nAvg, ry + 13), 2.4, c);

            // 右上：均值；右下：最低—最高
            MGDrawText([NSString stringWithFormat:@"%.0f°", st.avg],
                       NSMakeRect(x0 + cw - kMGCardPad - 58, ry + 2, 58, 15), 11.5, c,
                       NSFontWeightSemibold, NSTextAlignmentRight, YES);
            MGDrawText([NSString stringWithFormat:@"%.0f–%.0f", st.min, st.max],
                       NSMakeRect(x0 + cw - kMGCardPad - 58, ry + 15, 58, 12), 8.5, tertiary,
                       NSFontWeightRegular, NSTextAlignmentRight, YES);
        }
        cy += rowH * rowCount;

        // 悬停详情：最热/最冷是哪一组、超 80°C 的组数、传感器总数
        if ([self isCardHovered:key] && draw && s) {
            double hiV = NAN, loV = NAN;
            const char *hiName = "—", *loName = "—";
            int hot = 0, sensors = 0;
            for (int i = 0; i < rowCount; i++) {
                MGTempStat st = s.tempStats.group[groups[i].idx];
                if (st.count == 0 || isnan(st.avg)) continue;
                if (isnan(hiV) || st.avg > hiV) { hiV = st.avg; hiName = groups[i].name; }
                if (isnan(loV) || st.avg < loV) { loV = st.avg; loName = groups[i].name; }
                if (st.avg >= 80) hot++;
                sensors += st.count;
            }
            NSArray *cells = @[
                @[@"最热", isnan(hiV) ? @"—" : [NSString stringWithFormat:@"%@ %.0f°",
                                              [NSString stringWithUTF8String:hiName], hiV],
                  isnan(hiV) ? tertiary : MGTempColor(hiV)],
                @[@"最冷", isnan(loV) ? @"—" : [NSString stringWithFormat:@"%@ %.0f°",
                                              [NSString stringWithUTF8String:loName], loV],
                  isnan(loV) ? tertiary : MGTempColor(loV)],
                @[@"超 80°C", [NSString stringWithFormat:@"%d 组", hot],
                  hot > 0 ? MGAccentDanger() : tertiary],
                @[@"传感器", [NSString stringWithFormat:@"%d 个", sensors], tertiary],
            ];
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 逐点温度（每个 SMC key 一行） ----------
    {
        NSArray<MGTempReading *> *readings = s.tempReadings ?: @[];
        NSUInteger shown = MIN(readings.count, _tempRowLimit);
        const CGFloat titleH = 18, rowH = 22;
        CGFloat cardH = kMGCardPad + titleH + rowH * MAX((CGFloat)1, (CGFloat)shown) + kMGCardPad;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:@"sen.each" rect:NSMakeRect(x0, cardTop, cw, cardH)
                      tint:MGAccentWarm()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            MGDrawText(@"逐点温度", NSMakeRect(x0 + kMGCardPad, cy, 160, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            NSString *meta = readings.count > shown
                ? [NSString stringWithFormat:@"%lu / %lu 个", (unsigned long)shown,
                   (unsigned long)readings.count]
                : [NSString stringWithFormat:@"%lu 个", (unsigned long)readings.count];
            MGDrawText(meta, NSMakeRect(x0 + cw - kMGCardPad - 120, cy, 120, 14), 9.5,
                       tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;

        if (!readings.count && draw) {
            MGDrawText(@"未读到温度传感器", NSMakeRect(x0 + kMGCardPad, cy + 4, innerW, 15), 10,
                       tertiary, NSFontWeightRegular, NSTextAlignmentCenter, NO);
        }

        for (NSUInteger i = 0; i < shown; i++) {
            MGTempReading *r = readings[i];
            CGFloat ry = cy + rowH * i;
            if (!draw) continue;
            BOOL has = !isnan(r.value);
            MGDrawText(r.label, NSMakeRect(x0 + kMGCardPad, ry + 3, innerW - 76, 14), 10,
                       secondary, NSFontWeightRegular, NSTextAlignmentLeft, YES);
            NSString *val = has ? [NSString stringWithFormat:@"%.1f°C", r.value] : @"—";
            MGDrawText(val, NSMakeRect(x0 + cw - kMGCardPad - 70, ry + 2, 70, 15), 10.5,
                       has ? MGTempColor(r.value) : tertiary,
                       NSFontWeightMedium, NSTextAlignmentRight, YES);
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 系统信息 ----------
    {
        const CGFloat titleH = 18, rowH = 30;
        const int rows = 4;
        CGFloat cardH = kMGCardPad + titleH + rowH * rows + kMGCardPad;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            MGDrawText(@"系统", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
        }
        cy += titleH;

        NSArray *pairs = @[
            @[@"macOS",     s.osVersion.length ? s.osVersion : @"—"],
            @[@"芯片",       s.chipName.length ? s.chipName : @"—"],
            @[@"运行时长",   MGUptime(s.uptimeSeconds)],
            @[@"负载均值",   isnan(s.load1) ? @"—"
                : [NSString stringWithFormat:@"%.2f / %.2f / %.2f", s.load1, s.load5, s.load15]],
            @[@"进程数",     [NSString stringWithFormat:@"%d", s.processCount]],
            @[@"内存",       s.memory.total ? [NSString stringWithFormat:@"%.0f GB",
                                              s.memory.total / 1073741824.0] : @"—"],
            @[@"内核",       s.kernelVersion.length ? s.kernelVersion : @"—"],
            @[@"机型标识",   s.modelIdentifier.length ? s.modelIdentifier : @"—"],
        ];

        CGFloat colW = innerW / 2;
        for (NSUInteger i = 0; i < pairs.count; i++) {
            int col = i % 2, row = i / 2;
            CGFloat px = x0 + kMGCardPad + colW * col;
            CGFloat py = cy + rowH * row;
            if (!draw) continue;
            MGDrawText(pairs[i][0], NSMakeRect(px, py + 2, colW - 60, 13), 9.5, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
            MGDrawText(pairs[i][1], NSMakeRect(px, py + 15, colW - 14, 14), 11.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, YES);
        }
        cy += rowH * rows;

        y = cardTop + cardH;
    }

    return y;
}

@end
