//
//  MGPanelView+Memory.m
//  MonitorGent
//
//  内存页：内存环、App/联动/压缩分段、分页与进程占用。
//  布局从 y 往下排，返回排完后的 y；绘制由 draw 旗标控制。
//

#import "MGPanelViewInternal.h"

@implementation MGPanelView (Memory)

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

@end
