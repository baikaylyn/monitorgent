//
//  MGPanelView+Battery.m
//  MonitorGent
//
//  电池页：电量/健康度双环、充电状态、放电功率与温度曲线。
//  布局从 y 往下排，返回排完后的 y；绘制由 draw 旗标控制。
//

#import "MGPanelViewInternal.h"

@implementation MGPanelView (Battery)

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

@end
