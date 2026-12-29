//
//  MGPanelView+Circuit.m
//  MonitorGent
//
//  「电路」页：供电输入 / 整机功耗 / 端口供电与保护 / 反向供电检测。
//  全部数据来自采样器的 AppleSmartBattery 解析（MGPowerSourceInfo），不额外起进程。
//

#import "MGPanelViewInternal.h"
#include <math.h>

static NSString *MGPSWattsString(double w) {
    if (isnan(w)) return @"—";
    if (fabs(w) >= 10.0) return [NSString stringWithFormat:@"%.1f", w];
    return [NSString stringWithFormat:@"%.2f", w];
}

static void MGPSDrawPill(NSString *text, CGFloat x, CGFloat y, NSColor *tint, BOOL draw) {
    if (!draw || !text.length) return;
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

@implementation MGPanelView (Circuit)

- (CGFloat)layoutCircuitAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                         s:(MGSnapshot *)s draw:(BOOL)draw {
    NSColor *primary = [NSColor labelColor];
    NSColor *secondary = MGSecondary();
    NSColor *tertiary = MGTertiary();
    MGPowerSourceInfo *ps = s ? s.powerSource : nil;
    BOOL has = ps.available;

    // ========== 1. 供电输入 ==========
    {
        NSString *key = @"circuit.input";
        const CGFloat titleH = 18, heroH = 34, rowH = 18;
        const int rowCount = 3;
        CGFloat cardH = kMGCardPad + titleH + heroH + 2 + rowCount * rowH + kMGCardPad;
        CGFloat top = y;
        if (draw) MGDrawCard(NSMakeRect(x0, top, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, top, cw, cardH) tint:MGAccentPower()];
        CGFloat cy = top + kMGCardPad;

        int watts = has ? (int)ps.adapterWatts : s.adapterWatts;
        NSArray<NSNumber *> *menu = has ? ps.pdMenuVoltages : @[];
        NSString *sub = has && menu.count
            ? [NSString stringWithFormat:@"PD 第 %lu 档 · %.0f V",
               (unsigned long)MIN(menu.count, MAX(1, menu.count)), ps.negotiatedVoltageV]
            : @"未接电源";
        if (has && ps.negotiatedVoltageV <= 0.01) sub = @"适配器未协商";
        if (draw) {
            MGDrawText(@"供电输入", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            MGDrawText(sub, NSMakeRect(x0 + kMGCardPad + 100, cy, innerW - 100, 14), 9.5,
                       tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;

        if (draw) {
            NSColor *tint = watts > 0 ? MGAccentPower() : tertiary;
            MGDrawDot(NSMakePoint(x0 + kMGCardPad + 4, cy + 12), 3.2, tint);
            MGDrawText(watts > 0 ? [NSString stringWithFormat:@"%d", watts] : @"—",
                       NSMakeRect(x0 + kMGCardPad + 13, cy, 120, 30), 26, primary,
                       NSFontWeightSemibold, NSTextAlignmentLeft, YES);
            if (watts > 0) {
                MGDrawText(@"W", NSMakeRect(x0 + kMGCardPad + 76, cy + 13, 20, 14), 11,
                           secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
            }
            NSString *side = watts > 0 ? @"适配器锁定" : @"未接电源";
            MGDrawText(side, NSMakeRect(x0 + cw - kMGCardPad - 120, cy + 12, 120, 14), 9.5,
                       secondary, NSFontWeightMedium, NSTextAlignmentRight, NO);
        }
        cy += heroH + 2;

        NSString *neg = (has && ps.negotiatedVoltageV > 0)
            ? [NSString stringWithFormat:@"%.1f V × %.2f A", ps.negotiatedVoltageV, ps.negotiatedCurrentA]
            : @"—";
        NSMutableArray<NSString *> *menuStrs = [NSMutableArray array];
        for (NSNumber *v in menu) [menuStrs addObject:[NSString stringWithFormat:@"%.0f", v.doubleValue]];
        NSString *menuText = menuStrs.count ? [[menuStrs componentsJoinedByString:@" / "] stringByAppendingString:@" V"] : @"—";
        NSString *desc = has ? ps.adapterDesc : (s.adapterDesc ?: @"");
        NSString *fam = (has && desc.length)
            ? [NSString stringWithFormat:@"%@ · 0x%08x", desc, (unsigned int)(uint32_t)ps.adapterFamilyCode]
            : (desc.length ? desc : @"—");
        NSArray<NSArray *> *kvRows = @[
            @[@"当前协商", neg],
            @[@"可用 PD 档位", menuText],
            @[@"适配器", fam],
        ];
        for (NSArray *row in kvRows) {
            if (draw) {
                MGDrawText(row[0], NSMakeRect(x0 + kMGCardPad, cy + 2, 100, 13), 9.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
                MGDrawText(row[1], NSMakeRect(x0 + kMGCardPad + 100, cy + 2, innerW - 100, 13), 9.5,
                           secondary, NSFontWeightRegular, NSTextAlignmentRight, NO);
            }
            cy += rowH;
        }
        y = top + cardH + kMGGap;
    }

    // ========== 2. 整机功耗 ==========
    {
        NSString *key = @"circuit.load";
        const CGFloat titleH = 18, heroH = 32, meterH = 6, noteH = 16, rowH = 18;
        const int rowCount = 2;
        CGFloat cardH = kMGCardPad + titleH + heroH + 4 + meterH + 4 + noteH + rowCount * rowH + kMGCardPad - 2;
        CGFloat top = y;
        if (draw) MGDrawCard(NSMakeRect(x0, top, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, top, cw, cardH) tint:MGAccentPower()];
        CGFloat cy = top + kMGCardPad;

        double sysW = (has && !isnan(ps.systemPowerInW)) ? ps.systemPowerInW
                     : (s && !isnan(s.battery.inputW) ? s.battery.inputW : NAN);
        double battW = (has && !isnan(ps.batteryPowerW)) ? ps.batteryPowerW
                      : (s && !isnan(s.battery.chargeW) ? s.battery.chargeW : NAN);
        int adapterW = has ? (int)ps.adapterWatts : s.adapterWatts;

        if (draw) {
            MGDrawText(@"整机功耗", NSMakeRect(x0 + kMGCardPad, cy, 120, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            MGDrawText(@"PowerTelemetryData", NSMakeRect(x0 + kMGCardPad + 100, cy, innerW - 100, 14),
                       9.5, tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;
        if (draw) {
            MGDrawDot(NSMakePoint(x0 + kMGCardPad + 4, cy + 11), 3.2, MGAccentPower());
            NSString *num = MGPSWattsString(sysW);
            MGDrawText(num, NSMakeRect(x0 + kMGCardPad + 13, cy - 2, 140, 30), 24, primary,
                       NSFontWeightSemibold, NSTextAlignmentLeft, YES);
            CGFloat nw = MGTextWidth(num, 24, NSFontWeightSemibold, YES);
            MGDrawText(@"W", NSMakeRect(x0 + kMGCardPad + 13 + nw + 3, cy + 11, 20, 14), 11,
                       secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
            NSString *bside = isnan(battW) ? @"电池 —"
                : [NSString stringWithFormat:@"电池 %@ W", MGPSWattsString(battW)];
            MGDrawText(bside, NSMakeRect(x0 + cw - kMGCardPad - 120, cy + 10, 120, 14), 9.5,
                       secondary, NSFontWeightMedium, NSTextAlignmentRight, NO);
        }
        cy += heroH + 4;

        if (draw) {
            double frac = (adapterW > 0 && !isnan(sysW)) ? MIN(1.0, MAX(0.0, sysW / (double)adapterW)) : 0;
            NSRect track = NSMakeRect(x0 + kMGCardPad, cy, innerW, meterH);
            NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:track xRadius:3 yRadius:3];
            [MGTrackFill() setFill];
            [tp fill];
            if (frac > 0.005) {
                NSRect fillR = track;
                fillR.size.width = MAX(3, innerW * frac);
                NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:fillR xRadius:3 yRadius:3];
                [MGAccentPower() setFill];
                [fp fill];
            }
        }
        cy += meterH + 4;
        if (draw) {
            NSString *leftNote = adapterW > 0 ? [NSString stringWithFormat:@"占适配器 %d W", adapterW]
                                               : @"适配器功率未知";
            NSString *rightNote = (adapterW > 0 && !isnan(sysW))
                ? [NSString stringWithFormat:@"余量 %.1f W", MAX(0.0, adapterW - sysW)] : @"—";
            MGDrawText(leftNote, NSMakeRect(x0 + kMGCardPad, cy, innerW / 2, 12), 9, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
            MGDrawText(rightNote, NSMakeRect(x0 + kMGCardPad + innerW / 2, cy, innerW / 2, 12), 9,
                       tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += noteH;

        BOOL external = s && s.battery.external;
        BOOL charging = s && s.battery.charging;
        NSString *battState = external ? (charging ? @"AC 供电 · 正在充电" : @"AC 直供 · 未充电") : @"电池供电";
        NSArray<NSArray *> *kvRows = @[
            @[@"电池状态", battState],
            @[@"电池净功率", isnan(battW) ? @"—" : [NSString stringWithFormat:@"%@ W", MGPSWattsString(battW)]],
        ];
        for (NSArray *row in kvRows) {
            if (draw) {
                MGDrawText(row[0], NSMakeRect(x0 + kMGCardPad, cy + 2, 100, 13), 9.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
                MGDrawText(row[1], NSMakeRect(x0 + kMGCardPad + 100, cy + 2, innerW - 100, 13), 9.5,
                           secondary, NSFontWeightRegular, NSTextAlignmentRight, NO);
            }
            cy += rowH;
        }
        y = top + cardH + kMGGap;
    }

    // ========== 3. 端口供电与保护 ==========
    {
        NSString *key = @"circuit.ports";
        NSArray<MGPowerPortInfo *> *ports = has ? ps.ports : @[];
        const CGFloat titleH = 18, portRowH = 42, rowH = 18;
        const int rowCount = 2;
        NSInteger listCount = MAX((NSInteger)ports.count, 1);
        CGFloat cardH = kMGCardPad + titleH + listCount * portRowH + rowCount * rowH + kMGCardPad - 2;
        CGFloat top = y;
        if (draw) MGDrawCard(NSMakeRect(x0, top, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, top, cw, cardH) tint:MGAccentPower()];
        CGFloat cy = top + kMGCardPad;

        if (draw) {
            MGDrawText(@"端口供电与保护", NSMakeRect(x0 + kMGCardPad, cy, 140, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            NSString *sub = has
                ? [NSString stringWithFormat:@"%lu 口 · %@", (unsigned long)ports.count,
                   ps.protectionAbnormal ? @"保护计数异常" : @"保护计数正常"]
                : @"等待数据";
            MGDrawText(sub, NSMakeRect(x0 + kMGCardPad + 130, cy, innerW - 130, 14), 9.5,
                       ps.protectionAbnormal ? MGAccentDanger() : tertiary,
                       NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;

        if (!ports.count) {
            if (draw) {
                MGDrawText(has ? @"这台机器没有读到端口供电信息" : @"未读取到 AppleSmartBattery 端口数据",
                           NSMakeRect(x0 + kMGCardPad, cy + 8, innerW, 14), 9.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }
            cy += portRowH;
        }
        for (MGPowerPortInfo *p in ports) {
            if (draw) {
                NSRect badge = NSMakeRect(x0 + kMGCardPad, cy + 6, 28, 28);
                [[MGAccentPower() colorWithAlphaComponent:0.12] setFill];
                [[NSBezierPath bezierPathWithOvalInRect:badge] fill];
                MGDrawText([NSString stringWithFormat:@"%ld", (long)p.portIndex],
                           NSMakeRect(badge.origin.x, badge.origin.y + 7, 28, 14), 10.5,
                           MGAccentPower(), NSFontWeightSemibold, NSTextAlignmentCenter, YES);

                CGFloat tx = x0 + kMGCardPad + 36;
                NSString *title = p.name;
                MGDrawText(title, NSMakeRect(tx, cy + 5, 90, 14), 10, primary,
                           NSFontWeightSemibold, NSTextAlignmentLeft, NO);
                CGFloat tw = MGTextWidth(title, 10, NSFontWeightSemibold, NO);
                NSColor *roleTint = p.reversePower ? MGAccentDanger()
                                  : (p.role == MGPowerRoleSource ? MGAccentWarm() : MGAccentPower());
                MGPSDrawPill(p.roleText, tx + tw + 5, cy + 5, roleTint, draw);

                NSString *desc;
                if (!isnan(p.watts)) {
                    desc = [NSString stringWithFormat:@"PDP %.1f W · Vconn %.0f mW · FET 0x%lx",
                            p.pdPowerW, p.vconnW * 1000.0, (unsigned long)p.fetStatus];
                } else {
                    desc = [NSString stringWithFormat:@"%ld PDO · 最大 %.1f W · 角色 %@",
                            (long)p.npdos, p.maxPowerW, p.roleText];
                }
                MGDrawText(desc, NSMakeRect(tx, cy + 22, innerW - 36 - 76, 13), 8.8, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);

                NSString *big = isnan(p.watts)
                    ? (p.maxPowerW > 0 ? [NSString stringWithFormat:@"%.1f W", p.maxPowerW] : @"—")
                    : [NSString stringWithFormat:@"%.2f W", p.watts];
                NSString *small = isnan(p.watts)
                    ? (p.maxPowerW > 0 ? @"PD 上限" : @"—")
                    : [NSString stringWithFormat:@"过流 / 短路 %ld", (long)(p.shortDetectCount)];
                MGDrawText(big, NSMakeRect(x0 + cw - kMGCardPad - 86, cy + 6, 86, 15), 10.5,
                           p.reversePower ? MGAccentDanger() : primary, NSFontWeightSemibold,
                           NSTextAlignmentRight, YES);
                MGDrawText(small, NSMakeRect(x0 + cw - kMGCardPad - 96, cy + 23, 96, 12), 8.5,
                           p.reversePower ? MGAccentDanger() : tertiary, NSFontWeightRegular,
                           NSTextAlignmentRight, NO);
            }
            cy += portRowH;
        }

        NSString *swap = has
            ? [NSString stringWithFormat:@"%ld 次成功 · %ld 次失败",
               (long)ps.totalPwrRoleSwapCount, (long)ps.totalPwrRoleSwapFailCount] : @"—";
        NSString *prot = has
            ? [NSString stringWithFormat:@"过流 %ld · 短路 %ld · 硬复位 %ld",
               (long)ps.totalFetEnableFailCount, (long)ps.totalShortDetectCount,
               (long)ps.totalHardResetCount] : @"—";
        NSArray<NSArray *> *kvRows = @[
            @[@"角色交换（Pwr / Data）", swap],
            @[@"保护事件", prot],
        ];
        for (NSArray *row in kvRows) {
            if (draw) {
                MGDrawText(row[0], NSMakeRect(x0 + kMGCardPad, cy + 2, 140, 13), 9.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
                MGDrawText(row[1], NSMakeRect(x0 + kMGCardPad + 135, cy + 2, innerW - 135, 13), 9.5,
                           ps.protectionAbnormal ? MGAccentDanger() : secondary,
                           NSFontWeightRegular, NSTextAlignmentRight, NO);
            }
            cy += rowH;
        }
        y = top + cardH + kMGGap;
    }

    // ========== 4. 反向供电检测 ==========
    {
        NSString *key = @"circuit.reverse";
        BOOL fault = has && ps.reversePowerActive;
        const CGFloat titleH = 18, stateH = 20, descH = 18, rowH = 18;
        const int rowCount = 4;
        CGFloat cardH = kMGCardPad + titleH + stateH + descH + rowCount * rowH + kMGCardPad - 2;
        CGFloat top = y;
        if (draw) MGDrawCard(NSMakeRect(x0, top, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, top, cw, cardH)
                      tint:fault ? MGAccentDanger() : MGAccentPower()];
        CGFloat cy = top + kMGCardPad;

        if (draw) {
            MGDrawText(@"反向供电检测", NSMakeRect(x0 + kMGCardPad, cy, 140, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            NSString *sub = has ? [NSString stringWithFormat:@"FedDetails · %lu 路",
                                   (unsigned long)ps.ports.count] : @"等待数据";
            MGDrawText(sub, NSMakeRect(x0 + kMGCardPad + 120, cy, innerW - 120, 14), 9.5, tertiary,
                       NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;

        if (draw) {
            NSColor *tint = !has ? tertiary : (fault ? MGAccentDanger() : MGAccentBatt());
            MGDrawDot(NSMakePoint(x0 + kMGCardPad + 4, cy + 8), 3, tint);
            NSString *state = !has ? @"未读取到供电角色"
                : (fault ? @"检测到反向供电" : @"未检测到反向供电");
            MGDrawText(state, NSMakeRect(x0 + kMGCardPad + 14, cy + 1, innerW - 14, 15), 11,
                       fault ? MGAccentDanger() : primary, NSFontWeightSemibold,
                       NSTextAlignmentLeft, NO);
            if (fault) MGPSDrawPill(@"已记录", x0 + cw - kMGCardPad - 42, cy + 2, MGAccentDanger(), draw);
        }
        cy += stateH;

        if (draw) {
            NSString *desc;
            if (!has) desc = @"等待 AppleSmartBattery 返回端口角色";
            else if (fault) {
                NSMutableArray<NSString *> *names = [NSMutableArray array];
                for (MGPowerPortInfo *p in ps.reversePorts) [names addObject:p.name];
                desc = [NSString stringWithFormat:@"%@ 处于 Source 角色并检测到外部连接，已立即记录并弹窗",
                        [names componentsJoinedByString:@"、"]];
            } else {
                desc = [NSString stringWithFormat:@"端口角色 %@；Source 端口未检测到外部倒灌", ps.roleSummary];
            }
            MGDrawText(desc, NSMakeRect(x0 + kMGCardPad, cy, innerW, 14), 9.2, fault ? MGAccentDanger() : tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
        }
        cy += descH;

        BOOL anySource = NO;
        for (MGPowerPortInfo *p in ps.ports) if (p.role == MGPowerRoleSource) anySource = YES;
        NSArray<NSArray *> *kvRows = @[
            @[@"端口电源角色", has ? ps.roleSummary : @"—"],
            @[@"Source 能力", has ? (anySource ? @"端口可对外供电" : @"未启用") : @"—"],
            @[@"FET 使能失败", has ? [NSString stringWithFormat:@"%ld", (long)ps.totalFetEnableFailCount] : @"—"],
            @[@"高压恢复 / 硬复位", has ? [NSString stringWithFormat:@"%ld / %ld",
                                        (long)ps.totalHvRecoveryCount, (long)ps.totalHardResetCount] : @"—"],
        ];
        for (NSArray *row in kvRows) {
            if (draw) {
                MGDrawText(row[0], NSMakeRect(x0 + kMGCardPad, cy + 2, 150, 13), 9.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
                BOOL bad = [row[0] hasPrefix:@"FET"] && has && ps.totalFetEnableFailCount > 0;
                MGDrawText(row[1], NSMakeRect(x0 + kMGCardPad + 145, cy + 2, innerW - 145, 13), 9.5,
                           bad ? MGAccentDanger() : (fault && [row[0] isEqualToString:@"端口电源角色"] ? MGAccentDanger() : secondary),
                           NSFontWeightRegular, NSTextAlignmentRight, NO);
            }
            cy += rowH;
        }
        y = top + cardH + kMGGap;
    }

    return y;
}

@end