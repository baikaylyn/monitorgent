//
//  MGPanelView+Ports.m
//  MonitorGent
//
//  「接口」页：雷电 / USB4、USB-C 端口、扩展坞供电预算、USB 设备树。
//  接口树来自采样器 5 秒缓存的 system_profiler（MGInterfaceInfo），端口功率来自 MGPowerSourceInfo。
//

#import "MGPanelViewInternal.h"
#include <math.h>

static void MGPTDrawPill(NSString *text, CGFloat x, CGFloat y, NSColor *tint, BOOL draw) {
    if (!draw || !text.length) return;
    CGFloat w = MGTextWidth(text, 8.5, NSFontWeightSemibold, NO) + 10;
    NSRect r = NSMakeRect(x, y, w, 14);
    NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:r xRadius:4 yRadius:4];
    [[tint colorWithAlphaComponent:0.13] setFill];
    [bp fill];
    [[tint colorWithAlphaComponent:0.28] setStroke];
    bp.lineWidth = 1;
    [bp stroke];
    MGDrawText(text, NSMakeRect(x + 5, y + 1.5, w - 10, 11), 8.5, tint,
               NSFontWeightSemibold, NSTextAlignmentCenter, NO);
}

@implementation MGPanelView (Ports)

- (CGFloat)layoutPortsAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                        s:(MGSnapshot *)s draw:(BOOL)draw {
    NSColor *primary = [NSColor labelColor];
    NSColor *secondary = MGSecondary();
    NSColor *tertiary = MGTertiary();
    MGInterfaceInfo *iface = s ? s.interfaces : nil;
    MGPowerSourceInfo *ps = s ? s.powerSource : nil;
    BOOL hasPS = ps.available;
    NSArray<MGPowerPortInfo *> *ports = hasPS ? ps.ports : @[];

    NSMutableArray<MGPowerPortInfo *> *usbc = [NSMutableArray array];
    for (MGPowerPortInfo *p in ports) {
        if ([p.name hasPrefix:@"USB-C"]) [usbc addObject:p];
    }

    // ========== 1. 雷电 / USB4 接口 ==========
    if (!iface.available || iface.thunderboltPorts.count > 0) {
        NSString *key = @"ports.tb";
        NSArray<MGThunderboltPortInfo *> *tb = iface.available ? iface.thunderboltPorts : @[];
        const CGFloat titleH = 18, rowH = 42, noteH = 28;
        NSInteger n = MAX((NSInteger)tb.count, 1);
        BOOL anyConnected = NO;
        for (MGThunderboltPortInfo *p in tb) if (p.connected) anyConnected = YES;
        CGFloat note = (iface.available && tb.count > 0 && !anyConnected) ? noteH : 0;
        CGFloat cardH = kMGCardPad + titleH + n * rowH + note + kMGCardPad - 2;
        CGFloat top = y;
        if (draw) MGDrawCard(NSMakeRect(x0, top, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, top, cw, cardH) tint:MGAccentViolet()];
        CGFloat cy = top + kMGCardPad;

        if (draw) {
            MGDrawText(@"雷电 / USB4 接口", NSMakeRect(x0 + kMGCardPad, cy, 150, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            NSString *sub = !iface.available ? @"等待扫描"
                : (tb.count ? [NSString stringWithFormat:@"%lu 口 · %@",
                               (unsigned long)tb.count, anyConnected ? @"有连接" : @"无连接"]
                            : @"本机未报告");
            MGDrawText(sub, NSMakeRect(x0 + kMGCardPad + 130, cy, innerW - 130, 14), 9.5, tertiary,
                       NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;

        if (!tb.count) {
            if (draw) {
                MGDrawText(iface.available ? @"本机没有雷电 / USB4 总线信息" : @"正在读取接口信息…",
                           NSMakeRect(x0 + kMGCardPad, cy + 10, innerW, 14), 9.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }
            cy += rowH;
        }
        for (MGThunderboltPortInfo *p in tb) {
            if (draw) {
                NSRect badge = NSMakeRect(x0 + kMGCardPad, cy + 6, 28, 28);
                [[MGAccentViolet() colorWithAlphaComponent:p.connected ? 0.18 : 0.10] setFill];
                [[NSBezierPath bezierPathWithOvalInRect:badge] fill];
                MGDrawText(@"ϟ", NSMakeRect(badge.origin.x, badge.origin.y + 4, 28, 18), 13,
                           p.connected ? MGAccentViolet() : tertiary, NSFontWeightSemibold,
                           NSTextAlignmentCenter, NO);
                CGFloat tx = x0 + kMGCardPad + 36;
                MGDrawText(p.name, NSMakeRect(tx, cy + 5, 110, 14), 10,
                           p.connected ? primary : secondary, NSFontWeightSemibold,
                           NSTextAlignmentLeft, NO);
                CGFloat tw = MGTextWidth(p.name, 10, NSFontWeightSemibold, NO);
                MGPTDrawPill(p.connected ? @"已连接" : @"空", tx + tw + 5, cy + 5,
                             p.connected ? MGAccentBatt() : tertiary, draw);
                NSString *desc = [NSString stringWithFormat:@"%@%@ · %@",
                                  p.speed.length ? p.speed : @"速率 —",
                                  p.receptacleID.length ? [NSString stringWithFormat:@" · 口 %@", p.receptacleID] : @"",
                                  p.status];
                MGDrawText(desc, NSMakeRect(tx, cy + 22, innerW - 36 - 60, 13), 8.8, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
                MGDrawText(p.connected ? @"链路" : @"—", NSMakeRect(x0 + cw - kMGCardPad - 56, cy + 6, 56, 15),
                           10, p.connected ? primary : tertiary, NSFontWeightMedium,
                           NSTextAlignmentRight, NO);
                MGDrawText(p.connected ? @"在线" : @"无链路", NSMakeRect(x0 + cw - kMGCardPad - 64, cy + 23, 64, 12),
                           8.5, tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
            }
            cy += rowH;
        }
        if (note > 0 && draw) {
            MGDrawText(@"扩展坞走 USB 通道时不出现在雷电总线；可在右键菜单隐藏本卡。",
                       NSMakeRect(x0 + kMGCardPad, cy + 2, innerW, 14), 8.8, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
        }
        y = top + cardH + kMGGap;
    }

    // ========== 2. USB-C 端口 ==========
    {
        NSString *key = @"ports.usbc";
        const CGFloat titleH = 18, rowH = 42, lineH = 18;
        NSInteger n = MAX((NSInteger)usbc.count, 1);
        const int extraRows = 2;
        CGFloat cardH = kMGCardPad + titleH + n * rowH + extraRows * lineH + kMGCardPad - 2;
        CGFloat top = y;
        if (draw) MGDrawCard(NSMakeRect(x0, top, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, top, cw, cardH) tint:MGAccentPower()];
        CGFloat cy = top + kMGCardPad;

        NSInteger linked = 0;
        for (MGPowerPortInfo *p in usbc) {
            if ((!isnan(p.watts) && p.watts > 0.05) || p.externalConnected) linked++;
        }
        if (draw) {
            MGDrawText(@"USB-C 端口", NSMakeRect(x0 + kMGCardPad, cy, 140, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            NSString *sub = hasPS ? [NSString stringWithFormat:@"%ld 口 · %ld 口有连接",
                                     (long)usbc.count, (long)linked] : @"等待数据";
            MGDrawText(sub, NSMakeRect(x0 + kMGCardPad + 110, cy, innerW - 110, 14), 9.5, tertiary,
                       NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;

        if (!usbc.count) {
            if (draw) {
                MGDrawText(@"没有读到 USB-C 端口供电信息", NSMakeRect(x0 + kMGCardPad, cy + 10,
                                                                 innerW, 14), 9.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }
            cy += rowH;
        }
        for (MGPowerPortInfo *p in usbc) {
            if (draw) {
                NSRect badge = NSMakeRect(x0 + kMGCardPad, cy + 6, 28, 28);
                [[MGAccentPower() colorWithAlphaComponent:0.12] setFill];
                [[NSBezierPath bezierPathWithOvalInRect:badge] fill];
                MGDrawText([NSString stringWithFormat:@"%ld", (long)p.portIndex],
                           NSMakeRect(badge.origin.x, badge.origin.y + 7, 28, 14), 10.5,
                           MGAccentPower(), NSFontWeightSemibold, NSTextAlignmentCenter, YES);

                CGFloat tx = x0 + kMGCardPad + 36;
                MGDrawText(p.name, NSMakeRect(tx, cy + 5, 90, 14), 10, primary,
                           NSFontWeightSemibold, NSTextAlignmentLeft, NO);
                CGFloat tw = MGTextWidth(p.name, 10, NSFontWeightSemibold, NO);
                BOOL on = (!isnan(p.watts) && p.watts > 0.05) || p.externalConnected;
                NSColor *tagTint = p.reversePower ? MGAccentDanger() : (on ? MGAccentBatt() : tertiary);
                NSString *tag = p.reversePower ? @"反向供电" : (on ? @"已连接" : @"空");
                MGPTDrawPill(tag, tx + tw + 5, cy + 5, tagTint, draw);

                NSString *desc;
                if (!isnan(p.pdPowerW) && p.pdPowerW > 0) {
                    desc = [NSString stringWithFormat:@"PDP %.1f W · %.1f V × %.2f A · FET 0x%lx",
                            p.pdPowerW, p.configuredVoltageV, p.configuredCurrentA,
                            (unsigned long)p.fetStatus];
                } else {
                    desc = [NSString stringWithFormat:@"Attach %ld / Detach %ld · 角色 %@",
                            (long)p.attachCount, (long)p.detachCount, p.roleText];
                }
                MGDrawText(desc, NSMakeRect(tx, cy + 22, innerW - 36 - 62, 13), 8.8, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);

                NSString *big = isnan(p.watts) ? @"—" : [NSString stringWithFormat:@"%.2f W", p.watts];
                MGDrawText(big, NSMakeRect(x0 + cw - kMGCardPad - 78, cy + 6, 78, 15), 10.5,
                           p.reversePower ? MGAccentDanger() : primary, NSFontWeightSemibold,
                           NSTextAlignmentRight, YES);
                MGDrawText(@"端口功率", NSMakeRect(x0 + cw - kMGCardPad - 78, cy + 23, 78, 12), 8.5,
                           tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
            }
            cy += rowH;
        }

        for (int i = 0; i < 2; i++) {
            NSString *line = @"—";
            if (i < (int)usbc.count) {
                MGPowerPortInfo *p = usbc[i];
                line = [NSString stringWithFormat:@"@%ld 协商 PDP %.1f W · 配置 %.0f V / %.2f A",
                        (long)p.portIndex, p.pdPowerW, p.configuredVoltageV, p.configuredCurrentA];
            } else if (i == 0) {
                line = @"等待端口协商信息";
            }
            if (draw) {
                MGDrawText(line, NSMakeRect(x0 + kMGCardPad, cy + 2, innerW, 13), 9.2, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }
            cy += lineH;
        }
        y = top + cardH + kMGGap;
    }

    // ========== 3. 扩展坞供电预算 ==========
    {
        NSString *key = @"ports.budget";
        const CGFloat titleH = 18, heroH = 32, meterH = 6, noteH = 16, rowH = 18;
        const int rowCount = 3;
        CGFloat cardH = kMGCardPad + titleH + heroH + 4 + meterH + 4 + noteH + rowCount * rowH + kMGCardPad - 2;
        CGFloat top = y;
        if (draw) MGDrawCard(NSMakeRect(x0, top, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, top, cw, cardH) tint:MGAccentWarm()];
        CGFloat cy = top + kMGCardPad;

        double sumW = 0, sumPDP = 0;
        BOOL anyW = NO;
        for (MGPowerPortInfo *p in usbc) {
            if (!isnan(p.watts)) { sumW += p.watts; anyW = YES; }
            sumPDP += p.pdPowerW;
        }
        double declaredMA = 0;
        for (MGUSBDeviceInfo *d in iface.usbDevices) {
            if (d.busPowerUsedMA > 0) declaredMA += d.busPowerUsedMA;
        }
        double declaredW = declaredMA * 5.0 / 1000.0;

        if (draw) {
            MGDrawText(@"扩展坞供电预算", NSMakeRect(x0 + kMGCardPad, cy, 140, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            MGDrawText(@"三项口径不合成", NSMakeRect(x0 + kMGCardPad + 120, cy, innerW - 120, 14), 9.5,
                       tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;
        if (draw) {
            MGDrawDot(NSMakePoint(x0 + kMGCardPad + 4, cy + 11), 3.2, MGAccentWarm());
            NSString *num = anyW ? [NSString stringWithFormat:@"%.2f", sumW] : @"—";
            MGDrawText(num, NSMakeRect(x0 + kMGCardPad + 13, cy - 2, 140, 30), 24, primary,
                       NSFontWeightSemibold, NSTextAlignmentLeft, YES);
            CGFloat nw = MGTextWidth(num, 24, NSFontWeightSemibold, YES);
            if (anyW) MGDrawText(@"W", NSMakeRect(x0 + kMGCardPad + 13 + nw + 3, cy + 11, 20, 14), 11,
                                 secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
            MGDrawText(@"端口实测合计", NSMakeRect(x0 + cw - kMGCardPad - 120, cy + 10, 120, 14), 9.5,
                       secondary, NSFontWeightMedium, NSTextAlignmentRight, NO);
        }
        cy += heroH + 4;
        if (draw) {
            double frac = sumPDP > 0 ? MIN(1.0, MAX(0.0, sumW / sumPDP)) : 0;
            NSRect track = NSMakeRect(x0 + kMGCardPad, cy, innerW, meterH);
            NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:track xRadius:3 yRadius:3];
            [MGTrackFill() setFill];
            [tp fill];
            if (frac > 0.005) {
                NSRect fr = track;
                fr.size.width = MAX(3, innerW * frac);
                NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:fr xRadius:3 yRadius:3];
                [MGAccentWarm() setFill];
                [fp fill];
            }
        }
        cy += meterH + 4;
        if (draw) {
            MGDrawText(sumPDP > 0 ? [NSString stringWithFormat:@"PD 协商上限合计 %.1f W", sumPDP] : @"PD 协商上限未知",
                       NSMakeRect(x0 + kMGCardPad, cy, innerW, 12), 9, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
        }
        cy += noteH;

        NSArray<NSArray *> *kvRows = @[
            @[@"端口实测合计", anyW ? [NSString stringWithFormat:@"%.2f W", sumW] : @"—"],
            @[@"PD 协商上限合计", sumPDP > 0 ? [NSString stringWithFormat:@"%.1f W", sumPDP] : @"—"],
            @[@"下游声明电流合计", declaredMA > 0
                ? [NSString stringWithFormat:@"%.0f mA ≈ %.2f W", declaredMA, declaredW] : @"—"],
        ];
        for (NSArray *row in kvRows) {
            if (draw) {
                MGDrawText(row[0], NSMakeRect(x0 + kMGCardPad, cy + 2, 150, 13), 9.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
                MGDrawText(row[1], NSMakeRect(x0 + kMGCardPad + 140, cy + 2, innerW - 140, 13), 9.5,
                           secondary, NSFontWeightRegular, NSTextAlignmentRight, NO);
            }
            cy += rowH;
        }
        y = top + cardH + kMGGap;
    }

    // ========== 4. USB 设备树与功耗 ==========
    {
        NSString *key = @"ports.tree";
        NSArray<MGUSBDeviceInfo *> *devs = iface.usbDevices ?: @[];
        const CGFloat titleH = 18, rowH = 36, noteH = 26;
        const NSUInteger maxRows = 10;
        NSUInteger shown = MIN(devs.count, maxRows);
        NSInteger n = MAX((NSInteger)shown, 1);
        BOOL more = devs.count > maxRows;
        CGFloat cardH = kMGCardPad + titleH + n * rowH + noteH + (more ? 14 : 0) + kMGCardPad - 2;
        CGFloat top = y;
        if (draw) MGDrawCard(NSMakeRect(x0, top, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, top, cw, cardH) tint:MGAccentViolet()];
        CGFloat cy = top + kMGCardPad;

        if (draw) {
            MGDrawText(@"USB 设备树与功耗", NSMakeRect(x0 + kMGCardPad, cy, 150, 14), 10.5, secondary,
                       NSFontWeightMedium, NSTextAlignmentLeft, NO);
            NSString *sub = iface.available
                ? [NSString stringWithFormat:@"%lu 个节点 · %ld Hub",
                   (unsigned long)devs.count, (long)iface.usbHubCount]
                : @"等待扫描";
            MGDrawText(sub, NSMakeRect(x0 + kMGCardPad + 130, cy, innerW - 130, 14), 9.5, tertiary,
                       NSFontWeightRegular, NSTextAlignmentRight, NO);
        }
        cy += titleH;

        if (!shown) {
            if (draw) {
                MGDrawText(iface.available ? @"未发现 USB 设备" : @"正在读取 USB 设备树…",
                           NSMakeRect(x0 + kMGCardPad, cy + 8, innerW, 14), 9.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }
            cy += rowH;
        }
        for (NSUInteger i = 0; i < shown; i++) {
            MGUSBDeviceInfo *d = devs[i];
            if (draw) {
                CGFloat indent = MIN((CGFloat)d.depth, 3.0) * 8.0;
                CGFloat tx = x0 + kMGCardPad + indent;
                CGFloat avail = innerW - indent - 86;
                NSColor *dotColor = d.isHub ? MGAccentViolet() : MGAccentPower();
                MGDrawDot(NSMakePoint(tx + 3, cy + 10), 2.6, dotColor);
                MGDrawText(d.name, NSMakeRect(tx + 11, cy + 3, avail - 11, 14), 9.8,
                           d.isHub ? secondary : primary, NSFontWeightMedium,
                           NSTextAlignmentLeft, NO);
                NSMutableArray<NSString *> *parts = [NSMutableArray array];
                if (d.manufacturer.length) [parts addObject:d.manufacturer];
                if (d.vendorID.length) [parts addObject:[NSString stringWithFormat:@"%@:%@",
                                                         d.vendorID, d.productID]];
                if (d.speedText.length) [parts addObject:d.speedText];
                NSString *sub = parts.count ? [parts componentsJoinedByString:@" · "] : @"USB 设备";
                MGDrawText(sub, NSMakeRect(tx + 11, cy + 20, avail - 11, 12), 8.4, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);

                double w = d.busPowerUsedMA * 5.0 / 1000.0;
                NSString *big = d.busPowerUsedMA > 0
                    ? [NSString stringWithFormat:@"%.2f W", w] : @"0 W";
                MGDrawText(big, NSMakeRect(x0 + cw - kMGCardPad - 76, cy + 4, 76, 14), 9.8,
                           d.busPowerUsedMA > 0 ? primary : tertiary, NSFontWeightSemibold,
                           NSTextAlignmentRight, YES);
                NSString *ma = d.busPowerUsedMA > 0
                    ? [NSString stringWithFormat:@"%ld mA", (long)d.busPowerUsedMA]
                    : [NSString stringWithFormat:@"预算 %ld mA", (long)d.busPowerMA];
                MGDrawText(ma, NSMakeRect(x0 + cw - kMGCardPad - 86, cy + 20, 86, 12), 8.4, tertiary,
                           NSFontWeightRegular, NSTextAlignmentRight, NO);
            }
            cy += rowH;
        }
        if (more) {
            if (draw) {
                MGDrawText([NSString stringWithFormat:@"另有 %lu 个设备未展开",
                            (unsigned long)(devs.count - maxRows)],
                           NSMakeRect(x0 + kMGCardPad, cy, innerW, 12), 8.6, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }
            cy += 14;
        }
        if (draw) {
            NSString *line1 = @"功耗按 5 V × 设备声明的总线电流估算；自供电 Hub 的 0 W 不代表不耗电。";
            MGDrawText(line1, NSMakeRect(x0 + kMGCardPad, cy + 2, innerW, 12), 8.5, tertiary,
                       NSFontWeightRegular, NSTextAlignmentLeft, NO);
            if (iface.docksSummary.length) {
                MGDrawText([NSString stringWithFormat:@"hub：%@", iface.docksSummary],
                           NSMakeRect(x0 + kMGCardPad, cy + 14, innerW, 12), 8.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }
        }
        y = top + cardH + kMGGap;
    }

    return y;
}

@end