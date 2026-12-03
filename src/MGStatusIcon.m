//
//  MGStatusIcon.m
//  MonitorGent
//

#import "MGStatusIcon.h"
#include <math.h>

/// 内存压力颜色：严格对齐 macOS 活动监视器「内存压力」图表的系统色。
/// 正常 = systemGreen #34C759｜偏紧 = systemYellow #FFCC00｜危急 = systemRed #FF3B30
/// 注意：这里刻意写死 sRGB 值而不是取 NSColor.systemGreenColor ——
/// 离屏位图上下文里没有 appearance，动态系统色会按当前进程的绘制外观解析，
/// 深浅色切换时可能拿到 dark 变体（#30D158 / #FFD60A / #FF453A），和活动监视器不一致。
/// 下面三个值就是 system{Xxx}Color 在 sRGB 外观下的分量，原样使用即可保证「和系统同色」。
NSColor *MGPressureRingColor(int level) {
    if (level >= 4) return [NSColor colorWithSRGBRed:1.000 green:0.231 blue:0.188 alpha:1.0];  // 危急 #FF3B30
    if (level >= 2) return [NSColor colorWithSRGBRed:1.000 green:0.800 blue:0.000 alpha:1.0];  // 偏紧 #FFCC00
    return [NSColor colorWithSRGBRed:0.204 green:0.780 blue:0.349 alpha:1.0];                  // 正常 #34C759
}

/// 竖排胶囊液柱（替代原来的压力圆环）：
/// 白色（深色菜单栏）/深灰（浅色菜单栏）胶囊描边，内部透明，
/// 压力色从底部往上填充，填充高度 = fraction。参考图里内部不铺底，所以这里也不设轨道底色。
static void MGDrawGaugePill(NSRect box, double fraction, NSColor *color, BOOL dark) {
    CGFloat h = box.size.height;
    if (h < 3) return;

    // 胶囊宽高比：比温度计细管粗、比圆环窄，参考图约 0.45
    CGFloat w = MIN(box.size.width, h * 0.46);
    CGFloat cx = NSMidX(box);
    NSRect outer = NSMakeRect(cx - w / 2, NSMinY(box), w, h);
    CGFloat radius = w / 2;
    CGFloat lw = MAX(0.9, h * 0.052);

    NSColor *outline = dark ? [NSColor colorWithWhite:1.0 alpha:0.92]
                            : [NSColor colorWithWhite:0.18 alpha:0.85];

    NSBezierPath *shell = [NSBezierPath bezierPathWithRoundedRect:outer
                                                         xRadius:radius yRadius:radius];
    [outline setStroke];
    shell.lineWidth = lw;
    [shell stroke];

    double f = fraction;
    if (isnan(f)) f = 0;
    f = MAX(0.0, MIN(1.0, f));
    if (f <= 0.002) return;

    // 内腔：描边内侧再留一点缝，避免填充把白边糊掉（参考图缝隙约管高的 5%）
    CGFloat pad = lw * 0.65 + 0.25;
    CGFloat inW = w - 2 * (lw / 2 + pad);
    CGFloat inH = h - 2 * (lw / 2 + pad);
    if (inW < 1.0 || inH < 1.0) return;

    CGFloat fillH = MAX(1.0, inH * f);          // 只要有数值就至少给 1pt，别让小比例看不见
    CGFloat inR = inW / 2;
    NSRect liquid = NSMakeRect(cx - inW / 2, NSMinY(box) + lw / 2 + pad, inW, fillH);
    NSBezierPath *liquidPath = [NSBezierPath bezierPathWithRoundedRect:liquid
                                                               xRadius:inR yRadius:inR];
    [color setFill];
    [liquidPath fill];
}

NSImage *MGPressureRingImage(double fraction, int level, CGFloat pointSize, CGFloat scale,
                             BOOL dark) {
    if (scale <= 0) scale = 2.0;
    NSInteger px = (NSInteger)lround(pointSize * scale);
    if (px < 4) px = 4;

    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                    pixelsWide:px
                                                                    pixelsHigh:px
                                                                 bitsPerSample:8
                                                                 samplesPerPixel:4
                                                                        hasAlpha:YES
                                                                        isPlanar:NO
                                                                  colorSpaceName:NSDeviceRGBColorSpace
                                                                     bytesPerRow:0
                                                                    bitsPerPixel:0];
    if (!rep) return nil;

    rep.size = NSMakeSize(pointSize, pointSize);

    NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    if (!ctx) return nil;
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = ctx;

    MGDrawGaugePill(NSMakeRect(0, 0, pointSize, pointSize), fraction,
                    MGPressureRingColor(level), dark);

    [NSGraphicsContext restoreGraphicsState];

    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(pointSize, pointSize)];
    [image addRepresentation:rep];
    image.template = NO;   // 彩色图标，不能被菜单栏染成单色
    return image;
}

NSImage *MGPressureIconSheet(CGFloat cellSize) {
    CGFloat pad = 14;
    CGFloat count = 3;
    CGFloat w = cellSize * count + pad * (count + 1);
    CGFloat h = cellSize + pad * 2;

    NSImage *sheet = [[NSImage alloc] initWithSize:NSMakeSize(w, h)];
    [sheet lockFocus];

    [[NSColor colorWithSRGBRed:0.12 green:0.12 blue:0.13 alpha:1.0] setFill];
    NSRectFill(NSMakeRect(0, 0, w, h));

    struct { double fraction; int level; } cases[] = {
        {0.28, 1},   // 正常
        {0.62, 2},   // 偏紧
        {0.93, 4},   // 危急
    };
    for (int i = 0; i < 3; i++) {
        NSRect cell = NSMakeRect(pad + i * (cellSize + pad), pad, cellSize, cellSize);
        MGDrawGaugePill(cell, cases[i].fraction, MGPressureRingColor(cases[i].level), YES);
    }

    [sheet unlockFocus];
    return sheet;
}

#pragma mark - 温度计

NSColor *MGTempBandColor(double celsius, BOOL battery) {
    if (isnan(celsius)) return [NSColor colorWithSRGBRed:0.62 green:0.65 blue:0.70 alpha:1.0];
    if (battery) {
        // 电池温度分档（重新设计，贴合锂电池工作区间）：
        // <10 冰蓝｜10–20 青蓝｜20–35 舒适绿｜35–40 琥珀｜40–45 橙｜>=45 红
        if (celsius < 10) return [NSColor colorWithSRGBRed:0.35 green:0.78 blue:0.98 alpha:1.0]; // 冰蓝 #5AC8FA
        if (celsius < 20) return [NSColor colorWithSRGBRed:0.20 green:0.62 blue:0.90 alpha:1.0]; // 青蓝 #329EE6
        if (celsius < 35) return [NSColor colorWithSRGBRed:0.204 green:0.780 blue:0.349 alpha:1.0]; // 舒适绿 #34C759
        if (celsius < 40) return [NSColor colorWithSRGBRed:1.000 green:0.800 blue:0.000 alpha:1.0]; // 琥珀 #FFCC00
        if (celsius < 45) return [NSColor colorWithSRGBRed:1.000 green:0.584 blue:0.000 alpha:1.0]; // 橙 #FF9500
        return [NSColor colorWithSRGBRed:1.000 green:0.231 blue:0.188 alpha:1.0];                   // 红 #FF3B30
    }
    // SoC：<55 蓝、55–75 绿、75–88 橙、>=88 红
    if (celsius < 55) return [NSColor colorWithSRGBRed:0.31 green:0.63 blue:0.98 alpha:1.0];
    if (celsius < 75) return [NSColor colorWithSRGBRed:0.30 green:0.80 blue:0.47 alpha:1.0];
    if (celsius < 88) return [NSColor colorWithSRGBRed:0.99 green:0.66 blue:0.24 alpha:1.0];
    return [NSColor colorWithSRGBRed:0.96 green:0.32 blue:0.33 alpha:1.0];
}

/// 液柱在管内的高度比例：用一个温和的展示区间，避免低温时几乎看不见、高温时顶满
static double MGTempFillFraction(double celsius, BOOL battery) {
    if (isnan(celsius)) return 0.42;
    double lo = battery ? 15.0 : 35.0;
    double hi = battery ? 50.0 : 105.0;
    double f = (celsius - lo) / (hi - lo);
    return MAX(0.14, MIN(0.98, f));
}

/// 在非翻转坐标系里画温度计：(x, y) 为左下角，高度 h，颜色来自 band
static void MGDrawThermometer(NSRect box, double celsius, BOOL battery, BOOL dark) {
    CGFloat h = box.size.height;
    CGFloat cx = NSMidX(box);

    // 经典温度计比例：细管 + 明显更宽的球泡。球泡直径是管宽的 ~1.9 倍，
    // 这个比值在小尺寸下既能认出「温度计」，又不至于把管子挤成一条线。
    CGFloat tubeW  = h * 0.240;
    CGFloat tw2    = tubeW / 2;
    CGFloat bulbR  = h * 0.225;
    CGFloat bulbCy = NSMinY(box) + bulbR;
    CGFloat tubeTop = NSMaxY(box) - h * 0.015;
    CGFloat capR   = tw2;                 // 管顶圆头半径
    if (tubeTop - capR <= bulbCy) return;

    // 轮廓线宽：上限压到 h*5.2%，否则白边会把细管吞掉、整体糊成一个白胶囊
    CGFloat lw = MAX(0.75, h * 0.052);

    NSColor *band = MGTempBandColor(celsius, battery);

    // 玻璃外壳：深色菜单栏用白轮廓，浅色菜单栏用深灰轮廓，保证两种背景都看得清
    NSColor *outline = dark ? [NSColor colorWithWhite:1.0 alpha:0.92]
                            : [NSColor colorWithWhite:0.18 alpha:0.85];
    NSColor *shellFill = dark ? [NSColor colorWithWhite:1.0 alpha:0.13]
                              : [NSColor colorWithWhite:0.0 alpha:0.07];

    // ---- 一体轮廓：左壁上行 → 管顶圆头 → 右壁下行 → 绕球泡底回左壁 ----
    // 管壁与球泡的切点角度（管壁竖直边与圆的交点），保证轮廓平滑不出现台阶
    CGFloat cosA = MAX(-1.0, MIN(1.0, tw2 / bulbR));
    CGFloat A = acos(cosA) * 180.0 / 3.14159265358979323846;
    CGFloat yT = bulbCy + bulbR * sin(acos(cosA));   // 切点高度

    NSBezierPath *body = [NSBezierPath bezierPath];
    [body moveToPoint:NSMakePoint(cx - tw2, yT)];
    [body lineToPoint:NSMakePoint(cx - tw2, tubeTop - capR)];
    [body appendBezierPathWithArcWithCenter:NSMakePoint(cx, tubeTop - capR) radius:capR
                                 startAngle:180 endAngle:0 clockwise:YES];
    [body lineToPoint:NSMakePoint(cx + tw2, yT)];
    // 从右侧切点顺时针扫过球泡底部，回到左侧切点
    [body appendBezierPathWithArcWithCenter:NSMakePoint(cx, bulbCy) radius:bulbR
                                 startAngle:A endAngle:180.0 - A clockwise:YES];
    [body closePath];

    [shellFill setFill];
    [body fill];
    [outline setStroke];
    body.lineWidth = lw;
    [body stroke];

    // ---- 液柱：球泡内始终有颜色，管内心随温度上升 ----
    double f = MGTempFillFraction(celsius, battery);
    if (isnan(celsius)) {
        f = 0.42;
        band = MGTempBandColor(NAN, battery);
    }
    CGFloat colMaxTop = tubeTop - capR * 2.4;
    CGFloat liquidH = MAX(0.0, (colMaxTop - bulbCy) * f);
    // 液柱尽量贴住管壁内侧（小尺寸下才有足够像素显色），但不至于把轮廓盖没
    CGFloat colW = MAX(tubeW * 0.50, tubeW - lw * 1.2);

    // 球泡内液滴（略内缩，留出玻璃壁厚）
    // 注意：在空路径上 append 一条 0→360 的圆弧会得到零长度路径（画不出来），
    // 所以圆形一律用 bezierPathWithOvalInRect 构造。
    CGFloat dropR = bulbR - lw * 0.85;
    NSBezierPath *drop = [NSBezierPath bezierPathWithOvalInRect:
                          NSMakeRect(cx - dropR, bulbCy - dropR, dropR * 2, dropR * 2)];
    [band setFill];
    [drop fill];

    // 管内液柱：底部实色、顶部提亮，像真实液体的反光，比纯色更有玻璃感
    if (liquidH > 0.4) {
        NSRect liquid = NSMakeRect(cx - colW / 2, bulbCy, colW, liquidH);
        NSBezierPath *liquidPath = [NSBezierPath bezierPathWithRoundedRect:liquid
                                                                  xRadius:colW / 2 yRadius:colW / 2];
        NSColor *liquidTop = [band blendedColorWithFraction:0.42 ofColor:[NSColor whiteColor]];
        NSGradient *liquidGrad = [[NSGradient alloc] initWithStartingColor:band endingColor:liquidTop];
        [liquidGrad drawInBezierPath:liquidPath angle:90];   // 90° = 从下往上
    }

    // 球泡高光点：左上一点白，增强"玻璃球"体积感
    CGFloat hiR = bulbR * 0.24;
    CGFloat hx = cx - bulbR * 0.34, hy = bulbCy + bulbR * 0.34;
    NSBezierPath *hi = [NSBezierPath bezierPathWithOvalInRect:
                        NSMakeRect(hx - hiR, hy - hiR, hiR * 2, hiR * 2)];
    [[NSColor colorWithWhite:1.0 alpha:0.5] setFill];
    [hi fill];
}

NSImage *MGThermometerImage(double celsius, BOOL battery, CGFloat pointSize,
                            CGFloat scale, BOOL dark) {
    if (scale <= 0) scale = 2.0;
    CGFloat w = pointSize * 0.62;
    NSInteger pxW = (NSInteger)lround(w * scale);
    NSInteger pxH = (NSInteger)lround(pointSize * scale);
    if (pxW < 4) pxW = 4;
    if (pxH < 4) pxH = 4;

    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                    pixelsWide:pxW
                                                                    pixelsHigh:pxH
                                                                 bitsPerSample:8
                                                                 samplesPerPixel:4
                                                                        hasAlpha:YES
                                                                        isPlanar:NO
                                                                  colorSpaceName:NSDeviceRGBColorSpace
                                                                     bytesPerRow:0
                                                                    bitsPerPixel:0];
    if (!rep) return nil;
    rep.size = NSMakeSize(w, pointSize);

    NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    if (!ctx) return nil;
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = ctx;
    NSRect box = NSMakeRect(0, 0, w, pointSize);
    MGDrawThermometer(box, celsius, battery, dark);
    [NSGraphicsContext restoreGraphicsState];

    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(w, pointSize)];
    [image addRepresentation:rep];
    image.template = NO;   // 保留分色
    return image;
}

static CGFloat MGStatusTextWidth(NSString *s, NSFont *font) {
    if (s.length == 0) return 0;
    return ceil([s sizeWithAttributes:@{NSFontAttributeName: font}].width);
}

/// 在非翻转离屏上下文里把一行文字垂直居中画进高 h 的条带
static void MGStatusDrawText(NSString *s, CGFloat x, CGFloat h, CGFloat w,
                             NSFont *font, NSColor *color) {
    if (s.length == 0 || w <= 0) return;
    CGFloat textH = ceil(font.ascender - font.descender);
    CGFloat y = (h - textH) / 2.0;
    [s drawInRect:NSMakeRect(x, y, w, textH) withAttributes:@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
    }];
}

NSImage *MGStatusCompositeImage(double ringFrac, int pressureLevel, NSString *ringText,
                                BOOL showThermometer, double tempC, BOOL batteryTemp,
                                NSString *tempText, CGFloat ringSize, CGFloat scale, BOOL dark,
                                BOOL alert) {
    // 菜单栏排布：压力胶囊 压力数 ｜ 温度计 温度数
    // 文字也画进位图里，是为了能精确控制"图标-数字-分隔线"的节奏；
    // NSStatusItem 只有一个 image + 一个 attributedTitle，做不到图标夹在文字中间。
    if (scale <= 0) scale = 2.0;
    NSFont *font = [NSFont monospacedDigitSystemFontOfSize:11.5 weight:NSFontWeightMedium];

    const CGFloat gapIconText = 5.0;    // 图标 → 数字（胶囊窄，间距给够才不会贴住）
    const CGFloat gapTextSep  = 6.0;    // 数字 → 分隔线
    const CGFloat gapSepIcon  = 6.0;    // 分隔线 → 温度计
    const CGFloat gapIconText2 = 3.0;   // 温度计 → 温度
    const CGFloat sepW = 1.0;

    CGFloat h = ringSize;
    CGFloat pillW = ringSize * 0.46;    // 与 MGDrawGaugePill 的宽高比保持一致
    CGFloat ringTextW = MGStatusTextWidth(ringText, font);
    CGFloat thermoW = showThermometer ? ringSize * 0.70 : 0;
    CGFloat tempTextW = showThermometer ? MGStatusTextWidth(tempText, font) : 0;
    BOOL hasSep = (ringTextW > 0 && showThermometer);

    CGFloat x = 0;
    CGFloat ringX = x;
    x += pillW;
    CGFloat ringTextX = 0;
    if (ringTextW > 0) { x += gapIconText; ringTextX = x; x += ringTextW; }
    CGFloat sepX = 0;
    if (hasSep) { x += gapTextSep; sepX = x; x += sepW + gapSepIcon; }
    CGFloat thermoX = x;
    if (showThermometer) { x += thermoW + gapIconText2 + tempTextW; }
    CGFloat totalW = MAX(x, pillW);

    NSInteger pxW = (NSInteger)lround(totalW * scale);
    NSInteger pxH = (NSInteger)lround(h * scale);
    if (pxW <= 0 || pxH <= 0) return nil;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                    pixelsWide:pxW
                                                                    pixelsHigh:pxH
                                                                 bitsPerSample:8
                                                                 samplesPerPixel:4
                                                                        hasAlpha:YES
                                                                        isPlanar:NO
                                                                  colorSpaceName:NSDeviceRGBColorSpace
                                                                     bytesPerRow:0
                                                                    bitsPerPixel:0];
    if (!rep) return nil;
    rep.size = NSMakeSize(totalW, h);

    NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    if (!ctx) return nil;
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = ctx;

    // 注意：这里传 pillW 宽的盒子（不是 ringSize），否则会在图标盒里居中留出半侧空白，
    // 把「图标 → 数字」的间距吃掉，数字会贴到胶囊上。
    MGDrawGaugePill(NSMakeRect(ringX, 0, pillW, ringSize), ringFrac,
                    MGPressureRingColor(pressureLevel), dark);

    // 降频红点：贴在胶囊右上角外侧，不改变整体宽度预算（menu bar 已经很挤）
    if (alert) {
        CGFloat d = MAX(2.6, ringSize * 0.20);
        NSRect dotRect = NSMakeRect(ringX + pillW - d * 0.35, ringSize - d * 0.75, d, d);
        NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:dotRect];
        // 先垫一圈背景色描边，避免压在浅色壁纸上糊掉
        NSColor *halo = dark ? [NSColor colorWithWhite:0.10 alpha:1.0]
                             : [NSColor colorWithWhite:0.98 alpha:1.0];
        NSBezierPath *haloPath = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(dotRect, -1.2, -1.2)];
        [halo setFill];
        [haloPath fill];
        [[NSColor colorWithSRGBRed:0.95 green:0.30 blue:0.30 alpha:1.0] setFill];
        [dot fill];
    }

    // 数字用中性色（跟随菜单栏深浅），颜色只交给胶囊和温度计，
    // 这样和系统自带项目排在一起不突兀；彩色数字在浅色壁纸上尤其脏。
    NSColor *textColor = dark ? [NSColor colorWithWhite:0.96 alpha:1.0]
                              : [NSColor colorWithWhite:0.12 alpha:1.0];
    MGStatusDrawText(ringText, ringTextX, h, ringTextW, font, textColor);

    if (hasSep) {
        // 分隔线：细竖线比「｜」字形更干净，高度略小于图标
        NSColor *sepColor = dark ? [NSColor colorWithWhite:1.0 alpha:0.26]
                                 : [NSColor colorWithWhite:0.0 alpha:0.20];
        [sepColor setFill];
        NSRectFill(NSMakeRect(sepX, (h - h * 0.62) / 2.0, sepW, h * 0.62));
    }

    if (showThermometer) {
        CGFloat th = h * 0.96;
        MGDrawThermometer(NSMakeRect(thermoX, (h - th) / 2.0, thermoW, th),
                          tempC, batteryTemp, dark);
        MGStatusDrawText(tempText, thermoX + thermoW + gapIconText2, h, tempTextW,
                         font, textColor);
    }
    [NSGraphicsContext restoreGraphicsState];

    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(totalW, h)];
    [image addRepresentation:rep];
    image.template = NO;
    return image;
}

NSImage *MGTempIconSheet(CGFloat cellH) {
    CGFloat pad = 16;
    CGFloat count = 4;
    CGFloat cellW = cellH * 0.62;
    CGFloat w = cellW * count + pad * (count + 1);
    CGFloat h = cellH + pad * 2;

    NSImage *sheet = [[NSImage alloc] initWithSize:NSMakeSize(w, h)];
    [sheet lockFocus];
    [[NSColor colorWithSRGBRed:0.12 green:0.12 blue:0.13 alpha:1.0] setFill];
    NSRectFill(NSMakeRect(0, 0, w, h));

    double temps[] = {28.0, 62.0, 81.0, 95.0};
    for (int i = 0; i < count; i++) {
        NSRect cell = NSMakeRect(pad + i * (cellW + pad), pad, cellW, cellH);
        // lockFocus 的 NSImage 默认是翻转坐标系，转成左下原点
        NSRect flipped = NSMakeRect(cell.origin.x, h - cell.origin.y - cell.size.height,
                                    cell.size.width, cell.size.height);
        MGDrawThermometer(flipped, temps[i], NO, YES);   // 对照图是深色底
    }
    [sheet unlockFocus];
    return sheet;
}
