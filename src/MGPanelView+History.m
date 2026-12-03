//
//  MGPanelView+History.m
//  MonitorGent
//
//  「历史」页：时间范围 chips、四条回看曲线、降频判断、最近告警。
//  数据不由本页采集——宿主（MGAppDelegate）负责从 MGHistory 预取后回灌，
//  这样面板只做展示，离屏渲染时也能用 fixture 数据出图。
//

#import "MGPanelViewInternal.h"
#import "MGRegistry.h"

@implementation MGPanelView (History)

/// 曲线卡要画的四个指标（顺序即版面顺序）
static MGMetric MGHistoryPageMetrics[4] = {
    MGMetricPower, MGMetricCPUTemp, MGMetricMemoryUsed, MGMetricNetDown,
};

static NSColor *MGHistoryMetricColor(MGMetric m) {
    switch (m) {
        case MGMetricPower:     return MGAccentPower();
        case MGMetricCPUTemp:   return MGAccentWarm();
        case MGMetricMemoryUsed:return MGAccentMem();
        case MGMetricNetDown:   return MGAccentViolet();
        default:                return MGAccentPower();
    }
}

/// 把告警时间转成 HH:mm
static NSString *MGAlertTimeText(NSTimeInterval at) {
    static NSDateFormatter *df;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        df = [[NSDateFormatter alloc] init];
        df.dateFormat = @"HH:mm";
    });
    return [df stringFromDate:[NSDate dateWithTimeIntervalSinceReferenceDate:at]];
}

- (CGFloat)layoutHistoryAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                         s:(MGSnapshot *)s draw:(BOOL)draw {
    NSColor *secondary = MGSecondary();
    NSColor *tertiary  = MGTertiary();

    // ---------- 范围 chips ----------
    {
        const CGFloat chipH = 24;
        const CGFloat chipGap = 6;
        CGFloat segW = (innerW - chipGap * 2) / 3.0;

        for (int i = 0; i < MGHistoryRangeCount; i++) {
            _rangeRects[i] = NSMakeRect(x0 + kMGCardPad + (segW + chipGap) * i, y, segW, chipH);
        }
        if (draw) {
            for (int i = 0; i < MGHistoryRangeCount; i++) {
                NSRect r = NSInsetRect(_rangeRects[i], 0, 1);
                BOOL sel = (_historyRange == (MGHistoryRange)i);
                NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:8 yRadius:8];
                if (sel) {
                    NSShadow *sh = [[NSShadow alloc] init];
                    sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.22];
                    sh.shadowBlurRadius = 3;
                    sh.shadowOffset = NSMakeSize(0, 1);
                    [NSGraphicsContext saveGraphicsState];
                    [sh set];
                    [MGAccentSystemTint() setFill];
                    [p fill];
                    [NSGraphicsContext restoreGraphicsState];
                } else {
                    [MGTrackFill() setFill];
                    [p fill];
                }
                MGDrawText(MGHistoryRangeTitle((MGHistoryRange)i),
                           NSMakeRect(r.origin.x, r.origin.y + 4, r.size.width, 14), 10.5,
                           sel ? [NSColor labelColor] : secondary,
                           sel ? NSFontWeightSemibold : NSFontWeightMedium,
                           NSTextAlignmentCenter, NO);
            }
        }
        y += chipH + kMGGap;
    }

    // ---------- 降频判断 ----------
    {
        NSString *key = @"hist.throttle";
        const CGFloat headH = 17, statH = 30, barH = 5;
        CGFloat cardH = kMGCardPad + headH + statH + 8 + barH + 6 + 13 + kMGCardPad;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentWarm()];
        CGFloat cy = cardTop + kMGCardPad;

        MGThrottleState *th = self.throttleState;
        BOOL throttled = th.throttled;

        if (draw) {
            MGDrawText(@"降频判断", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);

            NSString *status = throttled ? @"正在降频" : @"正常";
            NSColor *statusColor = throttled ? MGAccentDanger()
                                             : (th ? MGAccentBatt() : tertiary);
            // 右上角状态胶囊
            CGFloat sw = MGTextWidth(status, 9.5, NSFontWeightSemibold, NO) + 16;
            NSRect pill = NSMakeRect(x0 + cw - kMGCardPad - sw, cy - 2, sw, 17);
            [[statusColor colorWithAlphaComponent:0.16] setFill];
            [[NSBezierPath bezierPathWithRoundedRect:pill xRadius:8 yRadius:8] fill];
            MGDrawText(status, NSMakeRect(pill.origin.x, pill.origin.y + 2, pill.size.width, 13),
                       9.5, statusColor, NSFontWeightSemibold, NSTextAlignmentCenter, NO);
        }
        cy += headH;

        if (draw) {
            CGFloat colW = innerW / 3.0;

            NSString *todayText = th ? [NSString stringWithFormat:@"%.0f 分钟",
                                        th.secondsToday / 60.0] : @"—";
            NSString *peakText = (th && MGHas(th.peakTempToday))
                ? [NSString stringWithFormat:@"%.1f °C", th.peakTempToday] : @"—";
            NSString *ratioText = @"—";
            if (th && MGHas(th.freqRatio)) {
                ratioText = [NSString stringWithFormat:@"%.0f%%", th.freqRatio * 100];
            }

            NSArray *stats = @[
                @[@"今日累计", todayText, throttled ? MGAccentDanger() : [NSColor labelColor]],
                @[@"今日峰值", peakText, secondary],
                @[@"P 核频率", ratioText, secondary],
            ];
            for (int i = 0; i < 3; i++) {
                NSArray *item = stats[i];
                CGFloat sx = x0 + kMGCardPad + colW * i;
                MGDrawText(item[1], NSMakeRect(sx, cy, colW - 8, 18), 15, item[2],
                           NSFontWeightSemibold, NSTextAlignmentLeft, YES);
                MGDrawText(item[0], NSMakeRect(sx, cy + 17, colW - 8, 12), 9, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }
        }
        cy += statH + 8;

        if (draw) {
            double frac = (th && MGHas(th.freqRatio)) ? th.freqRatio : 0;
            MGDrawBar(NSMakeRect(x0 + kMGCardPad, cy, innerW, barH), frac,
                      throttled ? MGAccentDanger() : MGAccentBatt());
        }
        cy += barH + 6;

        if (draw) {
            NSString *note = nil;
            if (throttled && th.reason.length) {
                note = [NSString stringWithFormat:@"%@ · 本次已持续 %.0f 秒",
                        th.reason, th.currentRun];
            } else if (th) {
                note = @"负载 > 45% 且 P 核降频、温度 ≥ 88°C 时判定";
            } else {
                note = @"等待采样…";
            }
            MGDrawText(note, NSMakeRect(x0 + kMGCardPad, cy, innerW, 13), 9,
                       throttled ? MGAccentDanger() : tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 四张回看曲线（2×2） ----------
    {
        const CGFloat cardW = (cw - kMGGap) / 2.0;
        const CGFloat headH = 15, valueH = 14, chartH = 34;
        CGFloat cardH = kMGCardPad + headH + valueH + 4 + chartH + kMGCardPad;

        for (int i = 0; i < 4; i++) {
            MGMetric m = MGHistoryPageMetrics[i];
            int col = i % 2, row = i / 2;
            CGFloat cardX = x0 + (cardW + kMGGap) * col;
            CGFloat cardTop = y + (cardH + kMGGap) * row;
            CGFloat cardInnerW = cardW - kMGCardPad * 2;

            NSString *key = [NSString stringWithFormat:@"hist.chart.%d", (int)m];
            if (draw) MGDrawCard(NSMakeRect(cardX, cardTop, cardW, cardH));
            [self registerCard:key rect:NSMakeRect(cardX, cardTop, cardW, cardH)
                          tint:MGHistoryMetricColor(m)];

            if (!draw) continue;

            CGFloat cy = cardTop + kMGCardPad;
            NSColor *tint = MGHistoryMetricColor(m);

            // 区间极值放标题行右侧：数值行留给当前读数，两块宽度互不打架
            NSArray<NSNumber *> *series = self.historySeries[@(m)];
            double lo = NAN, hi = NAN;
            for (NSNumber *num in series) {
                double v = num.doubleValue;
                if (isnan(v)) continue;
                if (isnan(lo) || v < lo) lo = v;
                if (isnan(hi) || v > hi) hi = v;
            }
            CGFloat titleW = MGTextWidth(MGMetricTitle(m), 9.5, NSFontWeightMedium, NO) + 4;
            MGDrawText(MGMetricTitle(m), NSMakeRect(cardX + kMGCardPad, cy, titleW, 13), 9.5,
                       secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
            if (MGHas(lo)) {
                NSString *range = [NSString stringWithFormat:@"%@ ~ %@",
                                   MGMetricFormat(m, lo), MGMetricFormat(m, hi)];
                MGDrawText(range, NSMakeRect(cardX + kMGCardPad + titleW, cy + 1,
                                            cardInnerW - titleW, 12), 8.5,
                           tertiary, NSFontWeightRegular, NSTextAlignmentRight, YES);
            }
            cy += headH;

            double current = MGMetricValue(m, s);
            NSString *currentText = MGHas(current) ? MGMetricFormat(m, current) : @"—";
            MGDrawText(currentText, NSMakeRect(cardX + kMGCardPad, cy, cardInnerW, 13), 12,
                       MGHas(current) ? [NSColor labelColor] : tertiary,
                       NSFontWeightSemibold, NSTextAlignmentLeft, YES);
            cy += valueH + 4;

            MGDrawHistoryCurve(series ?: @[], NSMakeRect(cardX + kMGCardPad, cy, cardInnerW, chartH),
                               tint, MGMetricFixedMax(m));
        }

        y += cardH * 2 + kMGGap;
    }

    // ---------- 最近告警 ----------
    {
        NSString *key = @"hist.alerts";
        NSArray<MGAlertEvent *> *events = self.alertEvents ?: @[];
        NSUInteger shown = MIN(events.count, (NSUInteger)3);
        const CGFloat headH = 17, rowH = 22;
        CGFloat cardH = kMGCardPad + headH + (shown ? rowH * shown : 16) + kMGCardPad;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentDanger()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            MGDrawText(@"最近告警", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            NSString *countText = events.count
                ? [NSString stringWithFormat:@"共 %lu 条", (unsigned long)events.count]
                : @"暂无";
            MGDrawText(countText, NSMakeRect(x0 + cw - kMGCardPad - 120, cy, 120, 14), 9.5,
                       tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += headH;

        if (draw) {
            if (!shown) {
                MGDrawText(@"还没有触发过告警", NSMakeRect(x0 + kMGCardPad, cy, innerW, 14), 9.5,
                           tertiary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }
            for (NSUInteger i = 0; i < shown; i++) {
                MGAlertEvent *e = events[i];
                CGFloat ry = cy + rowH * i;
                BOOL danger = (e.rule == MGAlertRuleTemp || e.rule == MGAlertRuleMemory);
                NSColor *dotColor = danger ? MGAccentDanger() : MGAccentWarm();

                MGDrawDot(NSMakePoint(x0 + kMGCardPad + 3, ry + 8), 2.6, dotColor);

                NSString *time = MGAlertTimeText(e.at);
                MGDrawText(time, NSMakeRect(x0 + cw - kMGCardPad - 40, ry + 1, 40, 12), 8.5,
                           tertiary, NSFontWeightRegular, NSTextAlignmentRight, YES);

                // 标题 + 详情同一行，超出裁剪，避免压到右侧时间
                [NSGraphicsContext saveGraphicsState];
                [[NSBezierPath bezierPathWithRect:
                  NSMakeRect(x0 + kMGCardPad + 11, ry, innerW - 58, rowH)] addClip];
                NSString *line = e.detail.length
                    ? [NSString stringWithFormat:@"%@  %@", e.title, e.detail] : e.title;
                MGDrawText(line, NSMakeRect(x0 + kMGCardPad + 11, ry + 1, innerW - 58, 13), 9.5,
                           secondary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
                [NSGraphicsContext restoreGraphicsState];
            }
        }

        y = cardTop + cardH + kMGGap;
    }

    return y;
}

@end
