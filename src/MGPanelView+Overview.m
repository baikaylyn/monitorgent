//
//  MGPanelView+Overview.m
//  MonitorGent
//
//  概览页：主功率/温度英雄卡、功率与温度曲线、CPU 与进程榜。
//  布局从 y 往下排，返回排完后的 y；绘制由 draw 旗标控制。
//

#import "MGPanelViewInternal.h"

@implementation MGPanelView (Overview)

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
