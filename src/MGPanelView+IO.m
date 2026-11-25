//
//  MGPanelView+IO.m
//  MonitorGent
//
//  I/O 页：网络吞吐与磁盘读写卡。
//  布局从 y 往下排，返回排完后的 y；绘制由 draw 旗标控制。
//

#import "MGPanelViewInternal.h"

@implementation MGPanelView (IO)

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

@end
