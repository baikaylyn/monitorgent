//
//  MGPanelView.m
//  MonitorGent
//
//  面板是手绘布局：一条自顶向下的游标走完，draw = NO 时只算高度。
//  四页：概览（功率/温度/CPU）、内存（环+分段+分页+进程）、电池、I/O（网络/磁盘）。
//  每张卡的高度在块首用常量算出，卡片底色必须先画，再画内容。
//

#import "MGPanelView.h"
#include <math.h>

static const CGFloat kMGWidth    = 360;   // 面板宽度
static const CGFloat kMGPad      = 12;    // 面板外边距
static const CGFloat kMGCardPad  = 14;    // 卡片内边距
static const CGFloat kMGRadius   = 18;    // 卡片圆角
static const CGFloat kMGGap      = 10;    // 卡片间距
static const CGFloat kMGTabH     = 26;    // 页签高度

/// 入场/切页时让环形仪表的弧长从 0 扫到目标值（1 = 不限制）
static CGFloat gMGRingSweep = 1.0;
/// 0…1 循环，驱动趋势图末端的呼吸光点
static CGFloat gMGPulse = 1.0;
/// 0…1：新样本到达后趋势图从右向左滑入的进度（1 = 已就位）
static CGFloat gMGScrollPhase = 1.0;

#pragma mark - 颜色

static NSColor *MGRGB(double r, double g, double b) {
    return [NSColor colorWithSRGBRed:r green:g blue:b alpha:1.0];
}

static NSColor *MGAdaptive(double darkWhite, double darkAlpha,
                           double lightWhite, double lightAlpha) {
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
        NSString *match = [appearance bestMatchFromAppearancesWithNames:
                           @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
        BOOL dark = [match isEqualToString:NSAppearanceNameDarkAqua];
        return dark ? [NSColor colorWithWhite:darkWhite alpha:darkAlpha]
                    : [NSColor colorWithWhite:lightWhite alpha:lightAlpha];
    }];
}

/// 同上，但按 RGB 给值（压力三色这类彩色文字用；MGAdaptive 只能给灰度）
static NSColor *MGAdaptiveRGB(double dr, double dg, double db,
                              double lr, double lg, double lb) {
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
        NSString *match = [appearance bestMatchFromAppearancesWithNames:
                           @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]];
        BOOL dark = [match isEqualToString:NSAppearanceNameDarkAqua];
        return dark ? [NSColor colorWithSRGBRed:dr green:dg blue:db alpha:1.0]
                    : [NSColor colorWithSRGBRed:lr green:lg blue:lb alpha:1.0];
    }];
}

// 这些颜色每帧要被调用几十次，必须复用实例：
// NSColor 的 dynamicProvider 每次调用都会新建对象，60/120fps 下就是明显的堆压力。
#define MG_CACHED_COLOR(name, expr) \
    static NSColor *name(void) { \
        static NSColor *c; static dispatch_once_t once; \
        dispatch_once(&once, ^{ c = (expr); }); \
        return c; \
    }

MG_CACHED_COLOR(MGCardFill,      MGAdaptive(1.0, 0.09, 1.0, 0.55))
MG_CACHED_COLOR(MGCardBorder,    MGAdaptive(1.0, 0.11, 0.0, 0.05))
MG_CACHED_COLOR(MGTrackFill,     MGAdaptive(1.0, 0.10, 0.0, 0.07))
MG_CACHED_COLOR(MGSecondary,     MGAdaptive(1.0, 0.66, 0.0, 0.60))
MG_CACHED_COLOR(MGTertiary,      MGAdaptive(1.0, 0.44, 0.0, 0.44))
MG_CACHED_COLOR(MGSelHover,      MGAdaptive(1.0, 0.06, 0.0, 0.045))
MG_CACHED_COLOR(MGDivider,       MGAdaptive(1.0, 0.18, 0.0, 0.10))

#pragma mark - 液态玻璃

/// 把一整层液态玻璃画到当前上下文。所有渐变都是 static 缓存，逐帧只做坐标变换，
/// 不会在 120fps 下反复分配对象。bounds 用翻转坐标系（原点左上，y 向下）。
static void MGDrawLiquidGlass(NSRect b, NSPoint spec, BOOL hasMouse, CGFloat pulse, BOOL dark) {
    CGContextRef cg = NSGraphicsContext.currentContext.CGContext;
    if (!cg) return;

    // 圆角裁切，保证所有光都收在面板轮廓内
    CGFloat outerR = kMGRadius + 8;
    [[NSBezierPath bezierPathWithRoundedRect:b xRadius:outerR yRadius:outerR] setClip];

    // ① 液体基底：上亮下沉，带一点冷色，让玻璃有厚度而不是一层白雾
    static NSGradient *baseDark, *baseLight;
    static dispatch_once_t baseOnce;
    dispatch_once(&baseOnce, ^{
        baseDark = [[NSGradient alloc] initWithColors:@[
            [NSColor colorWithSRGBRed:1.00 green:1.00 blue:1.00 alpha:0.075],
            [NSColor colorWithSRGBRed:0.74 green:0.80 blue:1.00 alpha:0.042],
            [NSColor colorWithSRGBRed:0.52 green:0.60 blue:0.96 alpha:0.020],
        ]];
        baseLight = [[NSGradient alloc] initWithColors:@[
            [NSColor colorWithSRGBRed:1.00 green:1.00 blue:1.00 alpha:0.34],
            [NSColor colorWithSRGBRed:0.88 green:0.92 blue:1.00 alpha:0.20],
            [NSColor colorWithSRGBRed:0.78 green:0.84 blue:1.00 alpha:0.11],
        ]];
    });
    [(dark ? baseDark : baseLight) drawInRect:b angle:-90];

    // ② 恒定镜面高光：即使没有鼠标，顶部也有一团柔和的透镜反光（离屏预览也看得见）
    static CGGradientRef lens;
    static dispatch_once_t lensOnce;
    dispatch_once(&lensOnce, ^{
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGFloat comps[] = {
            1.0, 1.0, 1.0, dark ? 0.14 : 0.34,
            1.0, 1.0, 1.0, dark ? 0.04 : 0.10,
            1.0, 1.0, 1.0, 0.0,
        };
        CGFloat locs[] = {0.0, 0.5, 1.0};
        lens = CGGradientCreateWithColorComponents(cs, comps, locs, 3);
        CGColorSpaceRelease(cs);
    });
    NSPoint lensCenter = NSMakePoint(NSMidX(b), b.size.height * 0.10);
    CGFloat lensR = MAX(b.size.width, b.size.height) * 0.72;
    CGContextDrawRadialGradient(cg, lens, lensCenter, 0, lensCenter, lensR,
                                kCGGradientDrawsBeforeStartLocation);

    // ③ 鼠标跟随的高光斑：像手指划过玻璃，亮斑缓动追随，带一圈冷色光晕
    if (hasMouse) {
        static CGGradientRef spot, halo;
        static dispatch_once_t spotOnce;
        dispatch_once(&spotOnce, ^{
            CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
            CGFloat c1[] = {1.0, 1.0, 1.0, 0.20, 1.0, 1.0, 1.0, 0.06, 1.0, 1.0, 1.0, 0.0};
            CGFloat c2[] = {0.62, 0.80, 1.0, 0.13, 0.70, 0.84, 1.0, 0.04, 0.8, 0.9, 1.0, 0.0};
            CGFloat locs[] = {0.0, 0.45, 1.0};
            spot = CGGradientCreateWithColorComponents(cs, c1, locs, 3);
            halo = CGGradientCreateWithColorComponents(cs, c2, locs, 3);
            CGColorSpaceRelease(cs);
        });
        CGFloat r = MAX(b.size.width, b.size.height) * 0.60;
        CGContextDrawRadialGradient(cg, halo, spec, 0, spec, r * 1.25,
                                    kCGGradientDrawsBeforeStartLocation);
        CGContextDrawRadialGradient(cg, spot, spec, 0, spec, r * 0.62,
                                    kCGGradientDrawsBeforeStartLocation);
    }

    // ④ 缓慢横移的流光带：一道窄的斜向亮带，随时间在面板上扫过
    static NSGradient *sweep;
    static dispatch_once_t sweepOnce;
    dispatch_once(&sweepOnce, ^{
        sweep = [[NSGradient alloc] initWithColors:@[
            [NSColor colorWithWhite:1.0 alpha:0.0],
            [NSColor colorWithWhite:1.0 alpha:dark ? 0.055 : 0.16],
            [NSColor colorWithWhite:1.0 alpha:dark ? 0.10 : 0.26],
            [NSColor colorWithWhite:1.0 alpha:dark ? 0.055 : 0.16],
            [NSColor colorWithWhite:1.0 alpha:0.0],
        ]];
    });
    CGFloat bandW = b.size.width * 0.75;
    CGFloat travel = b.size.width + bandW;
    CGFloat sweepX = -bandW + fmodf((float)pulse, 1.0f) * travel;
    [NSGraphicsContext saveGraphicsState];
    CGContextConcatCTM(cg, CGAffineTransformMake(1, 0, -0.22, 1, sweepX, 0));
    [sweep drawInRect:NSMakeRect(0, -b.size.height * 0.3, bandW, b.size.height * 1.6)
               angle:-90];
    [NSGraphicsContext restoreGraphicsState];

    // ⑤ 顶部内缘高光：一道紧贴边缘的亮线向下衰减，是玻璃"厚"的关键
    static NSGradient *topEdgeDark, *topEdgeLight;
    static dispatch_once_t topOnce;
    dispatch_once(&topOnce, ^{
        topEdgeDark = [[NSGradient alloc] initWithColors:@[
            [NSColor colorWithWhite:1.0 alpha:0.32],
            [NSColor colorWithWhite:1.0 alpha:0.10],
            [NSColor colorWithWhite:1.0 alpha:0.0],
        ]];
        topEdgeLight = [[NSGradient alloc] initWithColors:@[
            [NSColor colorWithWhite:1.0 alpha:0.70],
            [NSColor colorWithWhite:1.0 alpha:0.24],
            [NSColor colorWithWhite:1.0 alpha:0.0],
        ]];
    });
    [(dark ? topEdgeDark : topEdgeLight) drawInRect:NSMakeRect(0, 0, b.size.width, 30)
                                              angle:-90];

    // ⑥ 彩色折射：顶缘左冷右暖的一抹极淡色散
    static NSGradient *chroma;
    static dispatch_once_t chromaOnce;
    dispatch_once(&chromaOnce, ^{
        chroma = [[NSGradient alloc] initWithColors:@[
            [NSColor colorWithSRGBRed:0.45 green:0.78 blue:1.0 alpha:0.16],
            [NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:0.0],
            [NSColor colorWithSRGBRed:1.0 green:0.62 blue:0.82 alpha:0.13],
        ]];
    });
    [chroma drawInRect:NSMakeRect(0, 0, b.size.width, 16) angle:0];

    // ⑦ 底部内阴影 + 收边亮线：面板像一块有厚度的玻璃坐在桌面上
    static NSGradient *bottomDark, *bottomLight, *bottomRim;
    static dispatch_once_t bottomOnce;
    dispatch_once(&bottomOnce, ^{
        bottomDark = [[NSGradient alloc] initWithColors:@[
            [NSColor colorWithWhite:0.0 alpha:0.0],
            [NSColor colorWithWhite:0.0 alpha:0.22],
        ]];
        bottomLight = [[NSGradient alloc] initWithColors:@[
            [NSColor colorWithWhite:0.0 alpha:0.0],
            [NSColor colorWithWhite:0.0 alpha:0.10],
        ]];
        bottomRim = [[NSGradient alloc] initWithColors:@[
            [NSColor colorWithWhite:1.0 alpha:0.0],
            [NSColor colorWithWhite:1.0 alpha:dark ? 0.18 : 0.42],
        ]];
    });
    CGFloat sh = 34;
    [(dark ? bottomDark : bottomLight) drawInRect:NSMakeRect(0, b.size.height - sh, b.size.width, sh)
                                            angle:-90];
    [bottomRim drawInRect:NSMakeRect(0, b.size.height - 7, b.size.width, 7) angle:-90];
}


static NSColor *MGAccentPower(void) { return MGRGB(0.30, 0.76, 0.88); }
static NSColor *MGAccentMem(void)   { return MGRGB(0.45, 0.55, 0.98); }
static NSColor *MGAccentSystem(void){ return MGRGB(0.93, 0.42, 0.62); }
static NSColor *MGAccentBatt(void)  { return MGRGB(0.32, 0.78, 0.47); }
static NSColor *MGAccentWarm(void)  { return MGRGB(0.98, 0.65, 0.24); }
static NSColor *MGAccentDanger(void){ return MGRGB(0.95, 0.35, 0.36); }
static NSColor *MGAccentViolet(void){ return MGRGB(0.66, 0.52, 0.95); }

/// 系统强调色：跟随 macOS「系统设置 → 外观 → 强调色」，dynamic 颜色深浅自动适配。
/// 只用于中性交互选中态；分类序列色与绿/橙/红语义色保持固定，保证曲线可区分、状态不失真。
static NSColor *MGAccentSystemTint(void) {
    static NSColor *c; static dispatch_once_t once;
    dispatch_once(&once, ^{ c = [NSColor controlAccentColor]; });
    return c;
}

// 内存构成四色（对齐活动监视器内存环的观感：蓝=App、粉=联动、黄=已压缩、灰=可用）
static NSColor *MGMemApp(void)   { return MGRGB(0.31, 0.58, 1.00); }  // 蓝
static NSColor *MGMemWired(void) { return MGRGB(1.00, 0.38, 0.64); }  // 粉
static NSColor *MGMemComp(void)  { return MGRGB(1.00, 0.82, 0.10); }  // 黄
static NSColor *MGMemAvail(void) { return MGRGB(0.46, 0.46, 0.49); }  // 灰

static NSColor *MGTempColor(double t) {
    if (isnan(t)) return MGTertiary();
    struct { double t, r, g, b; } stops[] = {
        {30, 0.32, 0.64, 0.95},
        {55, 0.32, 0.78, 0.47},
        {75, 0.98, 0.65, 0.24},
        {95, 0.95, 0.35, 0.36},
    };
    int n = 4;
    if (t <= stops[0].t) return MGRGB(stops[0].r, stops[0].g, stops[0].b);
    if (t >= stops[n - 1].t) return MGRGB(stops[n - 1].r, stops[n - 1].g, stops[n - 1].b);
    for (int i = 0; i < n - 1; i++) {
        if (t <= stops[i + 1].t) {
            double k = (t - stops[i].t) / (stops[i + 1].t - stops[i].t);
            return MGRGB(stops[i].r + (stops[i + 1].r - stops[i].r) * k,
                         stops[i].g + (stops[i + 1].g - stops[i].g) * k,
                         stops[i].b + (stops[i + 1].b - stops[i].b) * k);
        }
    }
    return MGRGB(0.5, 0.5, 0.5);
}

// 内存压力三色：与菜单栏压力胶囊、系统语义完全一致（苹果原生 systemGreen/Yellow/Red）。
// 环是大色块，直接用纯色；文字要另走 MGPressureTextColor，纯黄在浅色底上读不清。
// 两者都缓存实例——这三个色每帧都会被取用，逐帧 new NSColor 会积堆压力。
static NSColor *MGPressureColor(int level) {
    static NSColor *ok, *warn, *crit;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ok   = MGRGB(0.204, 0.780, 0.349);   // #34C759
        warn = MGRGB(1.000, 0.800, 0.000);   // #FFCC00
        crit = MGRGB(1.000, 0.231, 0.188);   // #FF3B30
    });
    if (level >= 4) return crit;
    if (level >= 2) return warn;
    return ok;
}

// 同一套语义的「文字版」：浅色外观下换成苹果的深色变体，保证对比度
static NSColor *MGPressureTextColor(int level) {
    static NSColor *ok, *warn, *crit;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        ok   = MGAdaptiveRGB(0.204, 0.780, 0.349,  0.141, 0.541, 0.239);  // #34C759 / #248A3D
        warn = MGAdaptiveRGB(1.000, 0.800, 0.000,  0.749, 0.596, 0.000);  // #FFCC00 / #BF9800
        crit = MGAdaptiveRGB(1.000, 0.231, 0.188,  0.843, 0.082, 0.082);  // #FF3B30 / #D70015
    });
    if (level >= 4) return crit;
    if (level >= 2) return warn;
    return ok;
}

static NSString *MGPressureText(int level) {
    if (level >= 4) return @"危急";
    if (level >= 2) return @"偏紧";
    return @"正常";
}

#pragma mark - 文字

static NSFont *MGFont(CGFloat size, NSFontWeight weight, BOOL mono) {
    static NSMutableDictionary<NSString *, NSFont *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary dictionary]; });

    NSString *key = [NSString stringWithFormat:@"%.1f|%.0f|%d", size, (double)weight, (int)mono];
    NSFont *font = cache[key];
    if (!font) {
        font = mono ? [NSFont monospacedDigitSystemFontOfSize:size weight:weight]
                    : [NSFont systemFontOfSize:size weight:weight];
        if (font) cache[key] = font;
    }
    return font;
}

/// 渐变也按 (种类, 颜色) 缓存：每帧每张图新建 NSGradient 是纯浪费
static NSGradient *MGGradient(NSColor *color, NSArray<NSColor *> *stops, int kind) {
    static NSMutableDictionary<NSString *, NSGradient *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ cache = [NSMutableDictionary dictionary]; });

    NSString *key = [NSString stringWithFormat:@"%d|%p", kind, (__bridge void *)color];
    NSGradient *g = cache[key];
    if (!g) {
        g = [[NSGradient alloc] initWithColors:stops];
        if (g) cache[key] = g;
    }
    return g;
}

static void MGDrawText(NSString *text, NSRect rect, CGFloat size, NSColor *color,
                       NSFontWeight weight, NSTextAlignment align, BOOL mono) {
    if (!text.length) return;

    // 同一帧里大量文字是固定标签，属性串按 (文案, 字号, 字重, 对齐, 颜色) 缓存，
    // 避免每帧重复建 paragraphStyle / attribute 字典。带 alpha 的临时色会 miss，
    // 所以缓存有上限，超了直接清空。
    static NSMutableDictionary<NSString *, NSAttributedString *> *cache;
    static NSMutableParagraphStyle *alignStyles[3];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSMutableDictionary dictionary];
        for (int i = 0; i < 3; i++) {
            NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
            ps.alignment = (NSTextAlignment)(i == 0 ? NSTextAlignmentLeft
                                          : (i == 1 ? NSTextAlignmentRight : NSTextAlignmentCenter));
            ps.lineBreakMode = NSLineBreakByTruncatingTail;
            alignStyles[i] = ps;
        }
    });

    int ai = (align == NSTextAlignmentRight) ? 1 : (align == NSTextAlignmentCenter ? 2 : 0);
    NSString *key = [NSString stringWithFormat:@"%@|%.1f|%.0f|%d|%d|%p",
                     text, size, (double)weight, (int)mono, ai, (__bridge void *)color];
    NSAttributedString *as = cache[key];
    if (!as) {
        if (cache.count > 600) [cache removeAllObjects];
        as = [[NSAttributedString alloc] initWithString:text attributes:@{
            NSFontAttributeName: MGFont(size, weight, mono),
            NSForegroundColorAttributeName: color,
            NSParagraphStyleAttributeName: alignStyles[ai],
        }];
        cache[key] = as;
    }
    [as drawInRect:rect];
}

static CGFloat MGTextWidth(NSString *text, CGFloat size, NSFontWeight weight, BOOL mono) {
    return [text sizeWithAttributes:@{NSFontAttributeName: MGFont(size, weight, mono)}].width;
}

#pragma mark - 图形

static void MGDrawCard(NSRect rect) {
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:rect
                                                      xRadius:kMGRadius yRadius:kMGRadius];
    [MGCardFill() setFill];
    [p fill];

    // 实心卡片：不再叠液态玻璃高光。之前那层「上亮→中透→下微亮」的渐变
    // 在真实壁纸下会被 popover 材质放大成一道斜向光斑，看起来像渲染坏了。
    [MGCardBorder() setStroke];
    p.lineWidth = 1;
    [p stroke];
}

static void MGDrawBar(NSRect rect, double fraction, NSColor *color) {
    if (rect.size.width <= 0 || rect.size.height <= 0) return;
    CGFloat r = rect.size.height / 2;
    NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:r yRadius:r];
    [MGTrackFill() setFill];
    [track fill];

    if (fraction <= 0 || isnan(fraction)) return;
    if (fraction > 1) fraction = 1;
    NSRect fill = rect;
    fill.size.width = MAX(rect.size.height, rect.size.width * fraction);
    if (fill.size.width > rect.size.width) fill.size.width = rect.size.width;
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:fill xRadius:r yRadius:r];
    [color setFill];
    [p fill];
}

static void MGDrawRingDot(NSPoint center, CGFloat radius, CGFloat width, NSColor *color) {
    NSRect r = NSMakeRect(center.x - radius, center.y - radius, radius * 2, radius * 2);
    NSBezierPath *p = [NSBezierPath bezierPathWithOvalInRect:r];
    p.lineWidth = width;
    [color setStroke];
    [p stroke];
}

static void MGDrawDot(NSPoint center, CGFloat radius, NSColor *color) {
    NSRect r = NSMakeRect(center.x - radius, center.y - radius, radius * 2, radius * 2);
    NSBezierPath *p = [NSBezierPath bezierPathWithOvalInRect:r];
    [color setFill];
    [p fill];
}

/// 区间条：底色是量程，亮段是 min–max，圆点是平均值
/// 由一组温度样本自适应出条形量程：上下留 4°C 余量、按 5°C 取整；
/// 样本不足时回退 25–100°C。量程不按固定硬件假设，跟随当前实测温度区间伸缩。
static void MGTempAutoRange(double gMin, double gMax, BOOL hasSample, double *lo, double *hi) {
    if (!hasSample || isnan(gMin) || isnan(gMax)) { *lo = 25.0; *hi = 100.0; return; }
    double l = floor((gMin - 4.0) / 5.0) * 5.0;
    double h = ceil((gMax + 4.0) / 5.0) * 5.0;
    if (h - l < 20.0) { double mid = (l + h) / 2.0; l = mid - 10.0; h = mid + 10.0; }
    if (l < 0.0) l = 0.0;
    if (h > 110.0) h = 110.0;
    *lo = l; *hi = h;
}

static void MGDrawRangeBar(NSRect rect, double minV, double maxV, double avgV,
                           double lo, double hi, NSColor *color) {
    if (rect.size.width <= 0 || rect.size.height <= 0) return;
    CGFloat r = rect.size.height / 2;
    NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:r yRadius:r];
    [MGTrackFill() setFill];
    [track fill];

    if (isnan(minV) || isnan(maxV)) return;
    double a = MAX(0.0, MIN(1.0, (minV - lo) / (hi - lo)));
    double b = MAX(0.0, MIN(1.0, (maxV - lo) / (hi - lo)));
    if (b < a) { double t = a; a = b; b = t; }

    [NSGraphicsContext saveGraphicsState];
    [track addClip];
    CGFloat x1 = NSMinX(rect) + rect.size.width * a;
    CGFloat x2 = NSMinX(rect) + rect.size.width * b;
    [[color colorWithAlphaComponent:0.45] setFill];
    NSRectFill(NSMakeRect(x1, NSMinY(rect), MAX(1.5, x2 - x1), rect.size.height));
    [NSGraphicsContext restoreGraphicsState];

    if (!isnan(avgV)) {
        double k = MAX(0.0, MIN(1.0, (avgV - lo) / (hi - lo)));
        MGDrawDot(NSMakePoint(NSMinX(rect) + rect.size.width * k, NSMidY(rect)),
                  rect.size.height * 0.9, color);
    }
}


/// 环形仪表：12 点起顺时针，环心写数值，环下写标题
static void MGDrawRing(NSRect rect, double fraction, NSColor *color,
                       NSString *value, NSString *caption) {
    CGFloat diameter = MIN(rect.size.width, rect.size.height - 15);
    CGFloat lw = 9;
    NSPoint center = NSMakePoint(NSMidX(rect), NSMinY(rect) + diameter / 2);
    CGFloat radius = (diameter - lw) / 2 - 1;

    NSBezierPath *track = [NSBezierPath bezierPath];
    [track appendBezierPathWithArcWithCenter:center radius:radius
                                  startAngle:0 endAngle:360];
    track.lineWidth = lw;
    [MGTrackFill() setStroke];
    [track stroke];

    if (fraction > 0.001 && !isnan(fraction)) {
        double f = MIN(1.0, fraction) * MAX(0.0, MIN(1.0, gMGRingSweep));
        // 翻转坐标系里角度增大即视觉顺时针，从 12 点（-90°）起算
        NSBezierPath *arc = [NSBezierPath bezierPath];
        [arc appendBezierPathWithArcWithCenter:center radius:radius
                                    startAngle:-90
                                      endAngle:-90 + 360.0 * f
                                     clockwise:NO];
        arc.lineWidth = lw;
        arc.lineCapStyle = NSLineCapStyleRound;
        [color setStroke];
        [arc stroke];
    }

    // 环心数值：数字大、百分号小
    NSString *num = value;
    BOOL hasPct = [num hasSuffix:@"%"];
    if (hasPct) num = [num substringToIndex:num.length - 1];
    CGFloat numW = MGTextWidth(num, 17, NSFontWeightSemibold, YES);
    CGFloat pctW = hasPct ? MGTextWidth(@"%", 10, NSFontWeightMedium, NO) : 0;
    CGFloat totalW = numW + pctW;
    CGFloat nx = center.x - totalW / 2;
    MGDrawText(num, NSMakeRect(nx, center.y - 10, numW + 2, 20), 17, [NSColor labelColor],
               NSFontWeightSemibold, NSTextAlignmentLeft, YES);
    if (hasPct) {
        MGDrawText(@"%", NSMakeRect(nx + numW + 1, center.y + 1, pctW + 2, 12), 10,
                   MGSecondary(), NSFontWeightMedium,
                   NSTextAlignmentLeft, NO);
    }

    if (caption.length) {
        MGDrawText(caption, NSMakeRect(NSMinX(rect), NSMaxY(rect) - 13, rect.size.width, 13), 9.5,
                   MGTertiary(), NSFontWeightMedium, NSTextAlignmentCenter, NO);
    }
}

/// 分段彩色环：按比例把圆环切成多段，每段一种颜色（参考活动监视器内存构成环）。
/// fractions 之和可 <1（剩余部分只显示灰色轨道）；value/caption 同 MGDrawRing。
static void MGDrawSegmentedRing(NSRect rect, const double *fractions, NSColor * const *colors,
                                int count, NSString *value, NSString *caption) {
    CGFloat diameter = MIN(rect.size.width, rect.size.height - 15);
    CGFloat lw = 9;
    NSPoint center = NSMakePoint(NSMidX(rect), NSMinY(rect) + diameter / 2);
    CGFloat radius = (diameter - lw) / 2 - 1;

    NSBezierPath *track = [NSBezierPath bezierPath];
    [track appendBezierPathWithArcWithCenter:center radius:radius
                                  startAngle:0 endAngle:360];
    track.lineWidth = lw;
    [MGTrackFill() setStroke];
    [track stroke];

    double sweep = MAX(0.0, MIN(1.0, gMGRingSweep));
    double angle = -90.0;   // 12 点起，顺时针
    for (int i = 0; i < count; i++) {
        double f = fractions[i];
        if (isnan(f) || f <= 0.0005) continue;
        f = MIN(1.0, f) * sweep;
        double span = 360.0 * f;
        if (span < 0.3) continue;
        NSBezierPath *arc = [NSBezierPath bezierPath];
        [arc appendBezierPathWithArcWithCenter:center radius:radius
                                    startAngle:angle endAngle:angle + span
                                     clockwise:NO];
        arc.lineWidth = lw;
        arc.lineCapStyle = NSLineCapStyleButt;   // 分段之间不留圆头，避免互相压色
        [colors[i] setStroke];
        [arc stroke];
        angle += span;
    }

    // 环心数值：数字大、百分号小
    NSString *num = value;
    BOOL hasPct = [num hasSuffix:@"%"];
    if (hasPct) num = [num substringToIndex:num.length - 1];
    CGFloat numW = MGTextWidth(num, 17, NSFontWeightSemibold, YES);
    CGFloat pctW = hasPct ? MGTextWidth(@"%", 10, NSFontWeightMedium, NO) : 0;
    CGFloat totalW = numW + pctW;
    CGFloat nx = center.x - totalW / 2;
    MGDrawText(num, NSMakeRect(nx, center.y - 10, numW + 2, 20), 17, [NSColor labelColor],
               NSFontWeightSemibold, NSTextAlignmentLeft, YES);
    if (hasPct) {
        MGDrawText(@"%", NSMakeRect(nx + numW + 1, center.y + 1, pctW + 2, 12), 10,
                   MGSecondary(), NSFontWeightMedium, NSTextAlignmentLeft, NO);
    }
    if (caption.length) {
        MGDrawText(caption, NSMakeRect(NSMinX(rect), NSMaxY(rect) - 13, rect.size.width, 13), 9.5,
                   MGTertiary(), NSFontWeightMedium, NSTextAlignmentCenter, NO);
    }
}

/// 迷你面积图：淡网格 + 渐变填充 + 亮线 + 末端点
/// fixedMax > 0 时按 0…fixedMax 固定纵轴（叠加多序列必须用同一把尺子）
static void MGDrawSparklineScaled(NSArray<NSNumber *> *values, NSRect rect, NSColor *color,
                                  double fixedMax) {
    if (rect.size.width < 10 || rect.size.height < 10) return;

    // 整段曲线随相位左移：新样本从右边缘滑入，旧点向左推出，画面永远在动
    CGFloat phase = MAX(0.0, MIN(1.0, gMGScrollPhase));
    CGFloat shift = (1.0 - phase);   // 以「一个点距」为单位

    for (int i = 1; i <= 2; i++) {
        CGFloat gy = NSMinY(rect) + rect.size.height * i / 3.0;
        NSBezierPath *g = [NSBezierPath bezierPath];
        [g moveToPoint:NSMakePoint(NSMinX(rect), gy)];
        [g lineToPoint:NSMakePoint(NSMaxX(rect), gy)];
        [MGTrackFill() setStroke];
        g.lineWidth = 1;
        [g stroke];
    }

    NSMutableArray<NSNumber *> *pts = [NSMutableArray array];
    for (NSNumber *n in values) {
        if (!isnan(n.doubleValue)) [pts addObject:n];
    }
    if (pts.count < 2) {
        MGDrawText(@"采集趋势中…", rect, 9.5, MGTertiary(),
                   NSFontWeightRegular, NSTextAlignmentCenter, NO);
        return;
    }

    double minV, maxV;
    if (fixedMax > 0) {
        minV = 0;
        maxV = fixedMax;
    } else {
        minV = pts.firstObject.doubleValue, maxV = minV;
        for (NSNumber *n in pts) {
            double v = n.doubleValue;
            if (v < minV) minV = v;
            if (v > maxV) maxV = v;
        }
        if (maxV - minV < 0.01) { maxV += 0.5; minV -= 0.5; }
        double padV = (maxV - minV) * 0.2;
        minV -= padV;
        maxV += padV;
        if (minV < 0) minV = 0;
    }

    CGFloat stepX = rect.size.width / (CGFloat)(pts.count - 1);
    NSUInteger n = pts.count;

    // n 个真实点 + 1 个左侧虚拟点（用首点延展），保证滚动时左边缘不出现缺口
    NSPoint *xy = malloc(sizeof(NSPoint) * (n + 1));
    for (NSUInteger i = 0; i < n; i++) {
        double k = (pts[i].doubleValue - minV) / (maxV - minV);
        xy[i + 1] = NSMakePoint(NSMinX(rect) + stepX * i + shift * stepX,
                                NSMaxY(rect) - (CGFloat)k * rect.size.height);
    }
    xy[0] = NSMakePoint(xy[1].x - stepX, xy[1].y);

    NSUInteger total = n + 1;
    NSBezierPath *line = [NSBezierPath bezierPath];
    [line moveToPoint:xy[0]];
    for (NSUInteger i = 1; i < total; i++) {
        NSPoint mid = NSMakePoint((xy[i - 1].x + xy[i].x) / 2, (xy[i - 1].y + xy[i].y) / 2);
        [line curveToPoint:mid controlPoint1:xy[i - 1] controlPoint2:xy[i - 1]];
    }
    [line lineToPoint:xy[total - 1]];

    NSBezierPath *area = [NSBezierPath bezierPath];
    [area moveToPoint:NSMakePoint(NSMinX(rect), NSMaxY(rect))];
    [area lineToPoint:xy[0]];
    for (NSUInteger i = 1; i < total; i++) {
        NSPoint mid = NSMakePoint((xy[i - 1].x + xy[i].x) / 2, (xy[i - 1].y + xy[i].y) / 2);
        [area curveToPoint:mid controlPoint1:xy[i - 1] controlPoint2:xy[i - 1]];
    }
    [area lineToPoint:xy[total - 1]];
    [area lineToPoint:NSMakePoint(NSMaxX(rect), NSMaxY(rect))];
    [area closePath];

    // 裁剪到图表区域，滚出边界的部分自然被切掉
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRect:NSInsetRect(rect, 0, -1)] addClip];

    NSGradient *gradient = MGGradient(color, @[[color colorWithAlphaComponent:0.28],
                                              [color colorWithAlphaComponent:0.01]], 1);
    [gradient drawInBezierPath:area angle:-90];

    [color setStroke];
    line.lineWidth = 1.8;
    line.lineJoinStyle = NSLineJoinStyleRound;
    line.lineCapStyle = NSLineCapStyleRound;
    [line stroke];

    NSPoint tip = xy[total - 1];

    // 流光：一条高光带周期性地从左侧扫到右侧，只照亮已填充区域
    {
        CGFloat sweep = gMGPulse;
        CGFloat bandW = rect.size.width * 0.18;
        CGFloat bx = NSMinX(rect) - bandW + sweep * (rect.size.width + bandW * 2);
        [NSGraphicsContext saveGraphicsState];
        [area addClip];
        NSGradient *shine = MGGradient(color, @[[color colorWithAlphaComponent:0.0],
                                               [color colorWithAlphaComponent:0.26],
                                               [color colorWithAlphaComponent:0.16],
                                               [color colorWithAlphaComponent:0.0]], 2);
        [shine drawInRect:NSMakeRect(bx, NSMinY(rect), bandW, rect.size.height) angle:0];
        [NSGraphicsContext restoreGraphicsState];

        // 扫描线：一条竖着的细光柱扫过整块图表，动感最直接的来源
        CGFloat scanX = NSMinX(rect) + sweep * rect.size.width;
        static NSGradient *scan;
        static dispatch_once_t scanOnce;
        dispatch_once(&scanOnce, ^{
            scan = [[NSGradient alloc] initWithColors:@[
                [NSColor colorWithWhite:1.0 alpha:0.0],
                [NSColor colorWithWhite:1.0 alpha:0.13],
                [NSColor colorWithWhite:1.0 alpha:0.0],
            ]];
        });
        [scan drawInRect:NSMakeRect(scanX - 7, NSMinY(rect), 14, rect.size.height) angle:0];
        [[NSColor colorWithWhite:1.0 alpha:0.16] setFill];
        NSRectFillUsingOperation(NSMakeRect(scanX - 0.5, NSMinY(rect), 1, rect.size.height),
                                 NSCompositingOperationSourceOver);
    }

    // 末端：雷达波扩散 + 常驻亮点
    CGFloat ping = fmodf((float)gMGPulse * 1.0f, 1.0f);
    CGFloat wave = 0.5f + 0.5f * sinf((float)(gMGPulse * 2 * M_PI));
    MGDrawRingDot(tip, 2.6 + ping * 7.5, 1.0,
                  [color colorWithAlphaComponent:0.30 * (1.0 - ping)]);
    MGDrawDot(tip, 2.2 + wave * 2.6, [color colorWithAlphaComponent:0.10 + wave * 0.12]);
    MGDrawDot(tip, 2.4, color);

    [NSGraphicsContext restoreGraphicsState];
    free(xy);
}

static void MGDrawSparkline(NSArray<NSNumber *> *values, NSRect rect, NSColor *color) {
    MGDrawSparklineScaled(values, rect, color, 0);
}

/// 国家码徽章：emoji 国旗在离屏渲染里会落成方框，改用两字母胶囊，任何环境都可读
static void MGDrawCountryBadge(NSString *code, NSPoint p) {
    if (code.length != 2) return;
    NSRect r = NSMakeRect(p.x, p.y, 20, 13);
    NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:r xRadius:3 yRadius:3];
    [[NSColor colorWithWhite:1.0 alpha:0.13] setFill];
    [bp fill];
    MGDrawText([code uppercaseString], r, 9, [NSColor labelColor],
               NSFontWeightMedium, NSTextAlignmentCenter, NO);
}

#pragma mark - 格式化

static NSString *MGWatts(double w) {
    if (isnan(w)) return @"—";
    return fabs(w) < 10 ? [NSString stringWithFormat:@"%.2f", w]
                        : [NSString stringWithFormat:@"%.1f", w];
}

static NSString *MGTemp(double t) {
    if (isnan(t)) return @"—";
    return [NSString stringWithFormat:@"%.1f", t];
}

#pragma mark - 功率分流图

/// 一条桑基带：左端 x0 上沿 yA0 / 下沿 yA1，右端 x1 上沿 yB0 / 下沿 yB1
static void MGDrawFlowRibbon(CGFloat x0, CGFloat yA0, CGFloat yA1,
                             CGFloat x1, CGFloat yB0, CGFloat yB1, NSColor *color) {
    CGFloat mx = (x0 + x1) * 0.5;
    NSBezierPath *p = [NSBezierPath bezierPath];
    [p moveToPoint:NSMakePoint(x0, yA0)];
    [p curveToPoint:NSMakePoint(x1, yB0)
      controlPoint1:NSMakePoint(mx, yA0)
      controlPoint2:NSMakePoint(mx, yB0)];
    [p lineToPoint:NSMakePoint(x1, yB1)];
    [p curveToPoint:NSMakePoint(x0, yA1)
      controlPoint1:NSMakePoint(mx, yB1)
      controlPoint2:NSMakePoint(mx, yA1)];
    [p closePath];

    NSGradient *g = [[NSGradient alloc] initWithStartingColor:[color colorWithAlphaComponent:0.34]
                                                 endingColor:[color colorWithAlphaComponent:0.52]];
    [g drawInBezierPath:p angle:0];
}

/// 功率分流：左侧一条输入母线，右侧按瓦数分给 CPU/GPU/ANE/DRAM/其他/电池。
/// 带宽 ∝ 瓦数；所有分支之和 = 输入，差额并进「其他」，保证图是闭合的。
/// inputW = 适配器输入（用电池时是放电功率），sysW = 系统侧总功耗。
static void MGDrawPowerFlow(NSRect box, double inputW, double sysW,
                            double cpuW, double gpuW, double aneW, double dramW,
                            double battW, BOOL onAC) {
    if (box.size.height < 40 || box.size.width < 120) return;

    double cpu = isnan(cpuW) ? 0 : MAX(0.0, cpuW);
    double gpu = isnan(gpuW) ? 0 : MAX(0.0, gpuW);
    double ane = isnan(aneW) ? 0 : MAX(0.0, aneW);
    double dram = isnan(dramW) ? 0 : MAX(0.0, dramW);
    double soc = cpu + gpu + ane + dram;

    double sys = isnan(sysW) ? soc : sysW;
    double batt = isnan(battW) ? 0 : MAX(0.0, battW);

    // 画布总量 = 大字那个数（输入功率），「其他」吸收全部残差，
    // 这样图上各分支相加正好等于顶上的大字，不会出现「加起来比标题大 1 W」的困惑。
    double env = isnan(inputW) ? sys : inputW;
    if (batt > env) batt = 0;                       // 充电功率不可能大于总输入
    double other = MAX(0.0, env - soc - batt);
    env = soc + other + batt;                       // 读数为噪声时以分支之和为准

    double ws[6] = {cpu, gpu, ane, dram, other, batt};
    NSColor *cols[6] = {
        MGRGB(0.36, 0.72, 0.97),   // CPU 蓝
        MGAccentViolet(),          // GPU 紫
        MGAccentWarm(),            // ANE 橙
        MGRGB(0.34, 0.82, 0.72),   // DRAM 青
        MGRGB(0.56, 0.58, 0.64),   // 其他 灰（屏幕/SSD/风扇/转换损耗）
        MGAccentBatt(),            // 电池 绿
    };
    const char *names[6] = {"CPU", "GPU", "ANE", "DRAM", "其他", "电池"};
    BOOL used[6] = {YES, YES, YES, YES, YES, batt > 0.02};

    double total = 0;
    for (int i = 0; i < 6; i++) if (used[i]) total += ws[i];
    if (total < 0.05) {
        MGDrawText(@"采集趋势中…", box, 9.5, MGTertiary(),
                   NSFontWeightRegular, NSTextAlignmentCenter, NO);
        return;
    }

    // ---- 分支高度：按瓦数分配，给小值留最小可见高度，再把超出部分从不小于下限的项里按比例扣 ----
    const CGFloat nodeGap = 5.0, minH = 3.2;
    int n = 0;
    for (int i = 0; i < 6; i++) if (used[i]) n++;

    CGFloat avail = box.size.height - nodeGap * (n - 1);
    CGFloat hs[6] = {0};
    CGFloat sum = 0;
    for (int i = 0; i < 6; i++) {
        if (!used[i]) continue;
        hs[i] = MAX(minH, avail * (CGFloat)(ws[i] / total));
        sum += hs[i];
    }
    if (sum > avail) {
        CGFloat excess = sum - avail, flexible = 0;
        for (int i = 0; i < 6; i++) if (used[i] && hs[i] > minH) flexible += hs[i] - minH;
        if (flexible > 0.001) {
            for (int i = 0; i < 6; i++) {
                if (!used[i] || hs[i] <= minH) continue;
                hs[i] -= excess * (hs[i] - minH) / flexible;
            }
        }
    }

    // ---- 布局：右侧节点 + 标签，左侧母线 ----
    const CGFloat barW = 7.0, nodeW = 6.0;
    CGFloat sx = NSMinX(box);
    CGFloat nodeX = NSMaxX(box) - 96;
    CGFloat labelX = nodeX + nodeW + 8;
    CGFloat labelW = NSMaxX(box) - labelX;

    NSColor *srcColor = onAC ? MGAccentPower() : MGAccentBatt();
    NSBezierPath *src = [NSBezierPath bezierPathWithRoundedRect:
                         NSMakeRect(sx, NSMinY(box), barW, box.size.height)
                                                       xRadius:barW / 2 yRadius:barW / 2];
    [srcColor setFill];
    [src fill];

    CGFloat y = NSMinY(box);
    double cum = 0;

    // ---- 标签纵向位置先整体排一遍 ----
    // 以前是边画边往下推、到底了就硬夹住，最后几项会全挤在同一条线上（DRAM / 其他 叠字），
    // 而且最底一行还会压到下面的注释。这里先排好再统一回挪，行距始终不小于 14pt。
    const CGFloat labelTextH = 12.0, labelMinStep = 14.0;
    CGFloat centers[6] = {0};
    {
        CGFloat cy0 = NSMinY(box);
        for (int i = 0; i < 6; i++) {
            if (!used[i]) continue;
            centers[i] = cy0 + hs[i] / 2.0;
            cy0 += hs[i] + nodeGap;
        }
    }
    CGFloat lys[6] = {0};
    {
        CGFloat prev = -1e9;
        int first = -1, last = -1;
        for (int i = 0; i < 6; i++) {
            if (!used[i]) continue;
            CGFloat ly = centers[i] - labelTextH / 2.0;
            if (ly < prev + labelMinStep) ly = prev + labelMinStep;
            lys[i] = ly;
            prev = ly;
            if (first < 0) first = i;
            last = i;
        }
        // 底部溢出：整排上移，而不是把最后一行夹在边框上；顺便给下面的注释留 4pt
        CGFloat bottomLimit = NSMaxY(box) - 4 - labelTextH;
        CGFloat over = lys[last] - bottomLimit;
        if (over > 0) {
            for (int i = 0; i < 6; i++) if (used[i]) lys[i] -= over;
        }
        if (lys[first] < NSMinY(box)) {
            CGFloat d = NSMinY(box) - lys[first];
            for (int i = 0; i < 6; i++) if (used[i]) lys[i] += d;
        }
    }

    for (int i = 0; i < 6; i++) {
        if (!used[i]) continue;

        CGFloat h = hs[i];
        CGFloat tA = y, tB = y + h;                       // 目标节点上下沿
        CGFloat sA = NSMinY(box) + box.size.height * (CGFloat)(cum / total);
        CGFloat sB = NSMinY(box) + box.size.height * (CGFloat)((cum + ws[i]) / total);
        cum += ws[i];

        MGDrawFlowRibbon(sx + barW, sA, sB, nodeX, tA, tB, cols[i]);

        NSBezierPath *node = [NSBezierPath bezierPathWithRoundedRect:
                              NSMakeRect(nodeX, tA, nodeW, MAX(2.5, h))
                                                           xRadius:nodeW / 2 yRadius:nodeW / 2];
        [cols[i] setFill];
        [node fill];

        CGFloat ly = lys[i];
        NSString *val = [NSString stringWithFormat:@"%@W", MGWatts(ws[i])];
        MGDrawText([NSString stringWithUTF8String:names[i]],
                   NSMakeRect(labelX, ly + 1, labelW - 44, 12), 9.5, MGTertiary(),
                   NSFontWeightRegular, NSTextAlignmentLeft, NO);
        MGDrawText(val, NSMakeRect(labelX + labelW - 46, ly, 46, 12), 10.5, cols[i],
                   NSFontWeightSemibold, NSTextAlignmentRight, YES);

        y = tB + nodeGap;
    }
}
static NSString *MGGB(uint64_t bytes) {
    return [NSString stringWithFormat:@"%.1f", bytes / 1073741824.0];
}

static NSString *MGBytesShort(double b) {
    if (b < 1000) return [NSString stringWithFormat:@"%.0f B", b];
    if (b < 1024.0 * 1024) return [NSString stringWithFormat:@"%.0f KB", b / 1024.0];
    if (b < 1024.0 * 1024 * 1024) return [NSString stringWithFormat:@"%.1f MB", b / 1048576.0];
    if (b < 1024.0 * 1024 * 1024 * 1024) return [NSString stringWithFormat:@"%.2f GB", b / 1073741824.0];
    return [NSString stringWithFormat:@"%.2f TB", b / 1099511627776.0];
}

static NSString *MGUptime(double seconds) {
    if (isnan(seconds) || seconds <= 0) return @"—";
    int totalMin = (int)(seconds / 60.0);
    int days = totalMin / 1440, hours = (totalMin % 1440) / 60, mins = totalMin % 60;
    if (days > 0) return [NSString stringWithFormat:@"%d 天 %d 小时", days, hours];
    if (hours > 0) return [NSString stringWithFormat:@"%d 小时 %d 分", hours, mins];
    return [NSString stringWithFormat:@"%d 分钟", mins];
}

/// 当前供电状态：区分「电池供电 / 适配器供电 / 适配器顺便给电池充电」
static NSString *MGPowerStateText(MGSnapshot *s) {
    if (!s.battery.external && !s.power.onAC) return @"电池供电中";
    if (s.battery.charging) return @"适配器供电中·充电";
    if (s.battery.fullyCharged) return @"仅适配器供电·已充满";
    return @"仅适配器供电";
}

static NSString *MGRate(double bps) {
    if (isnan(bps) || bps < 0) return @"—";
    if (bps < 1) return @"0 B/s";
    return [MGBytesShort(bps) stringByAppendingString:@"/s"];
}

#pragma mark -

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
