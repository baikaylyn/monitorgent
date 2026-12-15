//
//  MGPanelView+Sensors.m
//  MonitorGent
//
//  传感器页：分组统计（温度/功耗/电压）与系统信息卡。
//  布局从 y 往下排，返回排完后的 y；绘制由 draw 旗标控制。
//

#import "MGPanelViewInternal.h"

@implementation MGPanelView (Sensors)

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

    // ---------- 更新（只有一个按钮，不暴露任何仓库信息） ----------
    {
        const CGFloat headH = 22, noteH = 14;
        CGFloat cardH = kMGCardPad + headH + noteH + kMGCardPad;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        CGFloat cy = cardTop + kMGCardPad;

        NSString *title = self.updateTitle.length ? self.updateTitle : @"检查更新";
        NSString *note = self.updateNote ?: @"";
        NSColor *chipFill = self.updateHighlight
            ? [MGAccentWarm() colorWithAlphaComponent:0.18]
            : [[NSColor labelColor] colorWithAlphaComponent:0.06];
        NSColor *chipText = self.updateHighlight ? MGAccentWarm() : secondary;

        CGFloat pillW = 92, pillH = 20;
        NSRect pill = NSMakeRect(x0 + cw - kMGCardPad - pillW, cy - 1, pillW, pillH);
        _updateRect = pill;

        if (draw) {
            MGDrawText(@"更新", NSMakeRect(x0 + kMGCardPad, cy + 3, 80, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            MGDrawText(note, NSMakeRect(x0 + kMGCardPad, cy + headH, innerW - pillW - 10, 13),
                       8.5, tertiary, NSFontWeightRegular, NSTextAlignmentLeft, NO);

            [chipFill setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:pillH / 2 yRadius:pillH / 2] fill];
            MGDrawText(title, NSMakeRect(pill.origin.x, pill.origin.y + 3, pill.size.width, 14),
                       9.5, chipText, NSFontWeightMedium, NSTextAlignmentCenter, NO);
        }
        y = cardTop + cardH;
    }

    return y;
}

@end
