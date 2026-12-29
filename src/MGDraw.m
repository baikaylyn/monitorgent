//
//  MGDraw.m
//  MonitorGent
//

#import "MGDraw.h"

#pragma mark - 绘制原语与格式化

// 这些颜色每帧要被调用几十次，必须复用实例：
// NSColor 的 dynamicProvider 每次调用都会新建对象，60/120fps 下就是明显的堆压力。
#pragma mark - 液态玻璃
/// 把一整层液态玻璃画到当前上下文。所有渐变都是 static 缓存，逐帧只做坐标变换，
/// 不会在 120fps 下反复分配对象。bounds 用翻转坐标系（原点左上，y 向下）。
void MGDrawLiquidGlass(NSRect b, NSPoint spec, BOOL hasMouse, CGFloat pulse, BOOL dark) {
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

    // ④ 已移除：原先有一条「缓慢横移的流光带」，随时间在面板上扫过。
    //    用户反馈玻璃层不要一直动的高光——静下来才像玻璃，不抢数据。
    //    （保留 pulse 参数是为了不改调用方签名，其它光效与呼吸点仍在用。）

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

NSString *MGPressureText(int level) {
    if (level >= 4) return @"危急";
    if (level >= 2) return @"偏紧";
    return @"正常";
}

void MGDrawText(NSString *text, NSRect rect, CGFloat size, NSColor *color,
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
    MGSurfaceMode surface = MGGetSurfaceMode();
    BOOL shadowed = (surface != MGSurfaceNormal);
    NSString *key = [NSString stringWithFormat:@"%@|%.1f|%.0f|%d|%d|%p|%d",
              text, size, (double)weight, (int)mono, ai, (__bridge void *)color, (int)surface];
    NSAttributedString *as = cache[key];
    if (!as) {
        if (cache.count > 600) [cache removeAllObjects];
        static NSShadow *outlineShadow;
        static dispatch_once_t shadowOnce;
        dispatch_once(&shadowOnce, ^{
            outlineShadow = [[NSShadow alloc] init];
            outlineShadow.shadowColor = [NSColor colorWithSRGBRed:0 green:0 blue:0 alpha:0.58];
            outlineShadow.shadowBlurRadius = 4.5;
            outlineShadow.shadowOffset = NSMakeSize(0, 0);
        });
        NSMutableDictionary *attrs = [@{
            NSFontAttributeName: MGFont(size, weight, mono),
            NSForegroundColorAttributeName: color,
            NSParagraphStyleAttributeName: alignStyles[ai],
        } mutableCopy];
        if (shadowed) attrs[NSShadowAttributeName] = outlineShadow;
        as = [[NSAttributedString alloc] initWithString:text attributes:attrs];
        cache[key] = as;
    }
    [as drawInRect:rect];
}

CGFloat MGTextWidth(NSString *text, CGFloat size, NSFontWeight weight, BOOL mono) {
    return [text sizeWithAttributes:@{NSFontAttributeName: MGFont(size, weight, mono)}].width;
}

#pragma mark - 图形
void MGDrawCard(NSRect rect) {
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

void MGDrawBar(NSRect rect, double fraction, NSColor *color) {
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

void MGDrawPill(NSString *text, CGFloat x, CGFloat y, NSColor *tint) {
    if (!text.length) return;
    CGFloat w = MGTextWidth(text, 8.5, NSFontWeightSemibold, NO) + 10;
    NSRect r = NSMakeRect(x, y, w, 14);
    NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:r xRadius:4 yRadius:4];
    [[tint colorWithAlphaComponent:0.14] setFill];
    [bp fill];
    [[tint colorWithAlphaComponent:0.28] setStroke];
    bp.lineWidth = 1;
    [bp stroke];
    MGDrawText(text, NSMakeRect(x + 5, y + 1.5, w - 10, 11), 8.5, tint,
               NSFontWeightSemibold, NSTextAlignmentCenter, NO);
}

void MGDrawRingDot(NSPoint center, CGFloat radius, CGFloat width, NSColor *color) {
    NSRect r = NSMakeRect(center.x - radius, center.y - radius, radius * 2, radius * 2);
    NSBezierPath *p = [NSBezierPath bezierPathWithOvalInRect:r];
    p.lineWidth = width;
    [color setStroke];
    [p stroke];
}

void MGDrawDot(NSPoint center, CGFloat radius, NSColor *color) {
    NSRect r = NSMakeRect(center.x - radius, center.y - radius, radius * 2, radius * 2);
    NSBezierPath *p = [NSBezierPath bezierPathWithOvalInRect:r];
    [color setFill];
    [p fill];
}

/// 区间条：底色是量程，亮段是 min–max，圆点是平均值
/// 由一组温度样本自适应出条形量程：上下留 4°C 余量、按 5°C 取整；
/// 样本不足时回退 25–100°C。量程不按固定硬件假设，跟随当前实测温度区间伸缩。
void MGTempAutoRange(double gMin, double gMax, BOOL hasSample, double *lo, double *hi) {
    if (!hasSample || isnan(gMin) || isnan(gMax)) { *lo = 25.0; *hi = 100.0; return; }
    double l = floor((gMin - 4.0) / 5.0) * 5.0;
    double h = ceil((gMax + 4.0) / 5.0) * 5.0;
    if (h - l < 20.0) { double mid = (l + h) / 2.0; l = mid - 10.0; h = mid + 10.0; }
    if (l < 0.0) l = 0.0;
    if (h > 110.0) h = 110.0;
    *lo = l; *hi = h;
}

void MGDrawRangeBar(NSRect rect, double minV, double maxV, double avgV,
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
void MGDrawRing(NSRect rect, double fraction, NSColor *color,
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
void MGDrawSegmentedRing(NSRect rect, const double *fractions, NSColor * const *colors,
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
void MGDrawSparklineScaled(NSArray<NSNumber *> *values, NSRect rect, NSColor *color,
                           double fixedMax) {
    if (rect.size.width < 10 || rect.size.height < 10) return;

    // 2026-12-17：去掉逐帧横向滚动。原先面积渐变随相位每帧做亚像素平移，
    // 在玻璃面板上会闪/发晕（用户 0.26.4 反馈），改为新样本到达时整段直接重绘。
    const CGFloat shift = 0.0;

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

    // 已移除（2026-11-26）：两条随时间自走的图表高光——
    //   ① 随序列色着色的「流光带」：序列是红色时，整条带子会跟着闪红；
    //   ② 白色「扫描线」：一根竖光柱整块图表来回扫。
    // 用户反馈「玻璃面板这个位置时不时闪红色」，两条都拆掉，图表只留数据本身。
    // 末端：常驻亮点。原先还有「雷达波向外扩散」和「光斑呼吸」两个随 pulse 变化的装饰，
    // 2026-11-26 一并去掉——图表里不再有任何随时间变化的元素，只有数据在动。
    MGDrawDot(tip, 2.4, color);

    [NSGraphicsContext restoreGraphicsState];
    free(xy);
}

void MGDrawSparkline(NSArray<NSNumber *> *values, NSRect rect, NSColor *color) {
    MGDrawSparklineScaled(values, rect, color, 0);
}

/// 曲线的纵轴范围。曲线本体和 hover 探针必须用同一套换算，否则探针点会浮在线上方或下方。
/// 返回 NO 表示数据不足（有效点少于 2 个），不要画。
static BOOL MGCurveScale(NSArray<NSNumber *> *values, NSArray<NSNumber *> *previous,
                         double fixedMax, double *outMin, double *outMax, double *outSpan) {
    NSInteger valid = 0;
    double minV = 0, maxV = 0;
    if (fixedMax > 0) {
        minV = 0;
        maxV = fixedMax;
        *outMin = minV; *outMax = maxV;
        *outSpan = (maxV - minV > 0) ? (maxV - minV) : 1;
        return YES;
    }
    // 对比模式下两条线必须共用一套坐标，否则「上周高」会被看成「本周低」
    for (NSArray<NSNumber *> *arr in @[values, previous ?: @[]]) {
        for (NSNumber *num in arr) {
            double v = num.doubleValue;
            if (isnan(v)) continue;
            valid++;
            if (valid == 1) { minV = maxV = v; continue; }
            if (v < minV) minV = v;
            if (v > maxV) maxV = v;
        }
    }
    if (valid < 2) return NO;
    if (maxV - minV < 0.01) { maxV += 0.5; minV -= 0.5; }
    double pad = (maxV - minV) * 0.15;
    minV -= pad;
    maxV += pad;
    if (minV < 0) minV = 0;
    *outMin = minV;
    *outMax = maxV;
    *outSpan = (maxV - minV > 0) ? (maxV - minV) : 1;
    return YES;
}

void MGDrawHistoryCurve(NSArray<NSNumber *> *values, NSArray<NSNumber *> *previous,
                        NSRect rect, NSColor *color, double fixedMax) {
    if (rect.size.width < 20 || rect.size.height < 10) return;

    // 网格：1/4、1/2、3/4 三条淡线，给读数一个参照
    for (int i = 1; i <= 3; i++) {
        CGFloat gy = NSMinY(rect) + rect.size.height * i / 4.0;
        NSBezierPath *g = [NSBezierPath bezierPath];
        [g moveToPoint:NSMakePoint(NSMinX(rect), gy)];
        [g lineToPoint:NSMakePoint(NSMaxX(rect), gy)];
        [MGTrackFill() setStroke];
        g.lineWidth = 1;
        [g stroke];
    }

    NSUInteger n = values.count;
    if (n < 2) {
        MGDrawText(@"暂无历史", rect, 9.5, MGTertiary(),
                   NSFontWeightRegular, NSTextAlignmentCenter, NO);
        return;
    }

    NSInteger validAll = 0;
    for (NSNumber *num in values) if (!isnan(num.doubleValue)) validAll++;
    if (validAll < 2) {
        MGDrawText(validAll == 0 ? @"暂无历史" : @"采集趋势中…", rect, 9.5, MGTertiary(),
                   NSFontWeightRegular, NSTextAlignmentCenter, NO);
        return;
    }

    double minV = 0, maxV = 0, span = 1;
    MGCurveScale(values, previous, fixedMax, &minV, &maxV, &span);

    CGFloat stepX = rect.size.width / (CGFloat)(n - 1);

    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRect:NSInsetRect(rect, 0, -1)] addClip];

    // 对比线先画：细虚线、同色但更淡，压在本周曲线下面，不抢主读数
    if (previous.count >= 2) {
        NSUInteger m = previous.count;
        CGFloat stepG = rect.size.width / (CGFloat)(m - 1);
        NSBezierPath *ghost = [NSBezierPath bezierPath];
        CGFloat dash[2] = {4.0, 3.0};
        [ghost setLineDash:dash count:2 phase:0];
        BOOL pen = NO;
        for (NSUInteger k = 0; k < m; k++) {
            double v = previous[k].doubleValue;
            if (isnan(v)) { pen = NO; continue; }
            if (v < minV) v = minV;
            if (v > maxV) v = maxV;
            CGFloat yy = NSMaxY(rect) - (CGFloat)((v - minV) / span) * rect.size.height;
            NSPoint p = NSMakePoint(NSMinX(rect) + stepG * (CGFloat)k, yy);
            if (!pen) { [ghost moveToPoint:p]; pen = YES; }
            else { [ghost lineToPoint:p]; }
        }
        // 用中性灰而不是同色：上周不该和本周抢「这是哪个指标」的颜色语义
        [[MGSecondary() colorWithAlphaComponent:0.55] setStroke];
        ghost.lineWidth = 1.0;
        [ghost stroke];
    }

    // 逐段画：遇到 NAN 就收笔，下一段另起，缺数据留空洞而不是拉一条直线过去
    NSUInteger i = 0;
    NSPoint lastValid = NSZeroPoint;
    BOOL hasLastValid = NO;

    while (i < n) {
        while (i < n && isnan(values[i].doubleValue)) i++;
        if (i >= n) break;

        NSUInteger start = i;
        NSUInteger end = i;
        while (end + 1 < n && !isnan(values[end + 1].doubleValue)) end++;

        NSUInteger count = end - start + 1;
        if (count >= 2) {
            NSPoint *pts = malloc(sizeof(NSPoint) * count);
            for (NSUInteger k = 0; k < count; k++) {
                double v = values[start + k].doubleValue;
                if (v < minV) v = minV;
                if (v > maxV) v = maxV;
                CGFloat yy = NSMaxY(rect) - (CGFloat)((v - minV) / span) * rect.size.height;
                pts[k] = NSMakePoint(NSMinX(rect) + stepX * (CGFloat)(start + k), yy);
            }

            NSBezierPath *area = [NSBezierPath bezierPath];
            [area moveToPoint:NSMakePoint(pts[0].x, NSMaxY(rect))];
            [area lineToPoint:pts[0]];
            NSBezierPath *line = [NSBezierPath bezierPath];
            [line moveToPoint:pts[0]];
            for (NSUInteger k = 1; k < count; k++) {
                NSPoint mid = NSMakePoint((pts[k - 1].x + pts[k].x) / 2,
                                          (pts[k - 1].y + pts[k].y) / 2);
                [line curveToPoint:mid controlPoint1:pts[k - 1] controlPoint2:pts[k - 1]];
                [area curveToPoint:mid controlPoint1:pts[k - 1] controlPoint2:pts[k - 1]];
            }
            [line lineToPoint:pts[count - 1]];
            [area lineToPoint:pts[count - 1]];
            [area lineToPoint:NSMakePoint(pts[count - 1].x, NSMaxY(rect))];
            [area closePath];

            NSGradient *gradient = MGGradient(color, @[[color colorWithAlphaComponent:0.24],
                                                      [color colorWithAlphaComponent:0.01]], 1);
            [gradient drawInBezierPath:area angle:-90];

            [color setStroke];
            line.lineWidth = 1.6;
            line.lineJoinStyle = NSLineJoinStyleRound;
            line.lineCapStyle = NSLineCapStyleRound;
            [line stroke];

            lastValid = pts[count - 1];
            hasLastValid = YES;
            free(pts);
        }

        i = end + 1;
    }

    // 末端亮点只落在最新的有效样本上；结尾是空洞时不画，避免误导「最后一个点在这里」
    if (hasLastValid && !isnan(values[n - 1].doubleValue)) {
        MGDrawDot(NSMakePoint(NSMinX(rect) + rect.size.width, lastValid.y), 2.4, color);
    }

    [NSGraphicsContext restoreGraphicsState];
}

/// 国家码徽章：emoji 国旗在离屏渲染里会落成方框，改用两字母胶囊，任何环境都可读
void MGDrawCountryBadge(NSString *code, NSPoint p) {
    if (code.length != 2) return;
    NSRect r = NSMakeRect(p.x, p.y, 20, 13);
    NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:r xRadius:3 yRadius:3];
    [[NSColor colorWithWhite:1.0 alpha:0.13] setFill];
    [bp fill];
    MGDrawText([code uppercaseString], r, 9, [NSColor labelColor],
        NSFontWeightMedium, NSTextAlignmentCenter, NO);
}

#pragma mark - 格式化
NSString *MGWatts(double w) {
    if (isnan(w)) return @"—";
    return fabs(w) < 10 ? [NSString stringWithFormat:@"%.2f", w]
                        : [NSString stringWithFormat:@"%.1f", w];
}

NSString *MGTemp(double t) {
    if (isnan(t)) return @"—";
    return [NSString stringWithFormat:@"%.1f", t];
}

#pragma mark - 功率分流图
/// 一条桑基带：左端 x0 上沿 yA0 / 下沿 yA1，右端 x1 上沿 yB0 / 下沿 yB1
void MGDrawFlowRibbon(CGFloat x0, CGFloat yA0, CGFloat yA1,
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
void MGDrawPowerFlow(NSRect box, double inputW, double sysW,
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

NSString *MGGB(uint64_t bytes) {
    return [NSString stringWithFormat:@"%.1f", bytes / 1073741824.0];
}

NSString *MGBytesShort(double b) {
    if (b < 1000) return [NSString stringWithFormat:@"%.0f B", b];
    if (b < 1024.0 * 1024) return [NSString stringWithFormat:@"%.0f KB", b / 1024.0];
    if (b < 1024.0 * 1024 * 1024) return [NSString stringWithFormat:@"%.1f MB", b / 1048576.0];
    if (b < 1024.0 * 1024 * 1024 * 1024) return [NSString stringWithFormat:@"%.2f GB", b / 1073741824.0];
    return [NSString stringWithFormat:@"%.2f TB", b / 1099511627776.0];
}

NSString *MGUptime(double seconds) {
    if (isnan(seconds) || seconds <= 0) return @"—";
    int totalMin = (int)(seconds / 60.0);
    int days = totalMin / 1440, hours = (totalMin % 1440) / 60, mins = totalMin % 60;
    if (days > 0) return [NSString stringWithFormat:@"%d 天 %d 小时", days, hours];
    if (hours > 0) return [NSString stringWithFormat:@"%d 小时 %d 分", hours, mins];
    return [NSString stringWithFormat:@"%d 分钟", mins];
}

/// 当前供电状态：区分「电池供电 / 适配器供电 / 适配器顺便给电池充电」
NSString *MGPowerStateText(MGSnapshot *s) {
    if (!s.battery.external && !s.power.onAC) return @"电池供电中";
    if (s.battery.charging) return @"适配器供电中·充电";
    if (s.battery.fullyCharged) return @"仅适配器供电·已充满";
    return @"仅适配器供电";
}

NSString *MGRate(double bps) {
    if (isnan(bps) || bps < 0) return @"—";
    if (bps < 1) return @"0 B/s";
    return [MGBytesShort(bps) stringByAppendingString:@"/s"];
}

double MGDrawCurveProbe(NSArray<NSNumber *> *values, NSArray<NSNumber *> *previous,
                        NSRect rect, NSUInteger index, double fixedMax, NSColor *color) {
    if (rect.size.width < 20 || values.count < 2 || index >= values.count) return NAN;
    double v = values[index].doubleValue;
    if (isnan(v)) return NAN;

    double minV = 0, maxV = 0, span = 1;
    if (!MGCurveScale(values, previous, fixedMax, &minV, &maxV, &span)) return NAN;

    if (v < minV) v = minV;
    if (v > maxV) v = maxV;
    CGFloat x = NSMinX(rect) + rect.size.width / (CGFloat)(values.count - 1) * (CGFloat)index;
    CGFloat y = NSMaxY(rect) - (CGFloat)((v - minV) / span) * rect.size.height;

    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRect:NSInsetRect(rect, 0, -1)] addClip];
    [[color colorWithAlphaComponent:0.38] setStroke];
    NSBezierPath *line = [NSBezierPath bezierPath];
    [line moveToPoint:NSMakePoint(x, NSMinY(rect))];
    [line lineToPoint:NSMakePoint(x, NSMaxY(rect))];
    line.lineWidth = 1;
    [line stroke];
    MGDrawDot(NSMakePoint(x, y), 2.4, color);
    [NSGraphicsContext restoreGraphicsState];
    return (double)y;
}
