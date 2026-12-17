//
//  MGPanelView+Fan.m
//  MonitorGent
//
//  风扇页（0.23.0 起，只读）。
//
//  设计取舍：
//  · 主卡只回答「现在转多快、为什么转」——转速大字 + 量程位置 + 撞上的是哪个温度；
//    不给一排参数，参数放悬停详情里（跟电池页、I/O 页的规矩一致）。
//  · 「谁在拉高转速」单独一张卡：转速本身没有意义，有意义的是「它在为哪个热源加班」。
//    这是本 App 跟纯风扇工具的区别——只监控、不讲故事的工具不会告诉你这一层。
//  · 没装调速组件时摆一张说明卡，写明「只读，不写 SMC」；不做灰按钮假装能点。
//  · 无风扇机型（FNum = 0）页签依然存在，页内展示「本机无风扇」说明卡，不显示任何转速/调速信息。
//

#import "MGPanelViewInternal.h"
#import "MGFanControl.h"

static const double kFanCurveMinT = 35.0;
static const double kFanCurveMaxT = 100.0;

@implementation MGPanelView (Fan)

/// 0–100 的「散热压力」：拿当前温度对 45–95 °C 做映射，只为给热源条一个统一刻度
static double MGFanHeatFrac(double t) {
    if (isnan(t)) return 0;
    double f = (t - 45.0) / (95.0 - 45.0);
    return MAX(0.0, MIN(1.0, f));
}

/// 风扇叶片：从轮毂出发、外端拉宽的弯曲叶形，绕中心均布 n 片。
/// 几何与 mockups/fan-panel-unlocked.html 的 buildFanBlades 完全一致（60 单位视框）。
static void MGDrawFanBlades(CGFloat cx, CGFloat cy, CGFloat scale, CGFloat rLen, CGFloat rWide,
                            int n, CGFloat angleDeg, NSColor *color) {
    for (int i = 0; i < n; i++) {
        NSBezierPath *p = [NSBezierPath bezierPath];
        [p moveToPoint:NSMakePoint(0, -rLen * 0.22)];
        [p curveToPoint:NSMakePoint(rWide * 0.82, -rLen)
           controlPoint1:NSMakePoint(rWide * 0.55, -rLen * 0.55)
           controlPoint2:NSMakePoint(rWide * 1.10, -rLen * 0.82)];
        [p curveToPoint:NSMakePoint(0, -rLen * 0.22)
           controlPoint1:NSMakePoint(rWide * 0.55, -rLen * 1.12)
           controlPoint2:NSMakePoint(rWide * 0.18, -rLen * 0.78)];
        [p closePath];
        NSAffineTransform *t = [NSAffineTransform transform];
        [t translateXBy:cx yBy:cy];
        [t rotateByDegrees:angleDeg + i * 360.0 / (CGFloat)n];
        [t scaleBy:scale];
        [p transformUsingAffineTransform:t];
        [[color colorWithAlphaComponent:0.9] setFill];
        [p fill];
    }
}

/// 主卡风扇盘：外圈是量程进度弧（转速占量程的比例，颜色跟当前热源温度），里面 5 片叶跟着角度转。
/// 转速 0 时叶片不动，只留灰轨道；转速越快弧越长、越亮。
static void MGDrawFanDisc(NSRect box, CGFloat angleDeg, double frac, NSColor *ringColor) {
    CGFloat cx = NSMidX(box), cy = NSMidY(box);
    CGFloat s = box.size.width / 60.0;
    CGFloat r = 26.5 * s;
    CGFloat lw = 3.2 * s;

    NSBezierPath *track = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - r, cy - r, r * 2, r * 2)];
    track.lineWidth = lw;
    [[[NSColor labelColor] colorWithAlphaComponent:0.10] setStroke];
    [track stroke];

    if (frac > 0.002) {
        // 用户空间 y 向下：270° 是正上方，角度递增在视觉上就是顺时针（从 12 点开始画）
        NSBezierPath *arc = [NSBezierPath bezierPath];
        [arc appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy) radius:r
                                    startAngle:270.0
                                      endAngle:270.0 + 360.0 * MAX(0.0, MIN(1.0, frac))
                                     clockwise:NO];
        arc.lineWidth = lw;
        arc.lineCapStyle = NSLineCapStyleRound;
        [[ringColor colorWithAlphaComponent:0.55 + 0.45 * MAX(0.0, MIN(1.0, frac))] setStroke];
        [arc stroke];
    }

    MGDrawFanBlades(cx, cy, s, 23, 11, 5, angleDeg, MGAccentSystem());

    NSBezierPath *hub = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - 6 * s, cy - 6 * s, 12 * s, 12 * s)];
    [[NSColor windowBackgroundColor] setFill];
    [hub fill];
    hub.lineWidth = 1.6 * s;
    [[MGAccentSystem() colorWithAlphaComponent:0.95] setStroke];
    [hub stroke];
}

/// 逐台风扇行里的小风扇（16px，无外圈弧）
static void MGDrawFanMini(NSRect box, CGFloat angleDeg) {
    CGFloat cx = NSMidX(box), cy = NSMidY(box);
    CGFloat s = box.size.width / 20.0;
    MGDrawFanBlades(cx, cy, s, 8, 3.8, 5, angleDeg, MGAccentSystem());
    CGFloat hr = 2.2 * s;
    NSBezierPath *hub = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - hr, cy - hr, hr * 2, hr * 2)];
    [[NSColor windowBackgroundColor] setFill];
    [hub fill];
    hub.lineWidth = 1.4 * s;
    [[MGAccentSystem() colorWithAlphaComponent:0.9] setStroke];
    [hub stroke];
}

- (CGFloat)layoutFanAt:(CGFloat)y x0:(CGFloat)x0 cw:(CGFloat)cw innerW:(CGFloat)innerW
                     s:(MGSnapshot *)s draw:(BOOL)draw {
    NSColor *primary   = [NSColor labelColor];
    NSColor *secondary = MGSecondary();
    NSColor *tertiary  = MGTertiary();

    const MGFans fans = s.fans;

    // 首个风扇在量程里的位置（0–1），主卡与热源卡文案共用
    double fanFrac = 0;
    if (fans.count > 0) {
        double r0 = fans.fan[0].actualRPM, m0 = fans.fan[0].minRPM, x0r = fans.fan[0].maxRPM;
        if (!isnan(r0) && !isnan(m0) && !isnan(x0r) && x0r > m0) {
            fanFrac = MAX(0.0, MIN(1.0, (r0 - m0) / (x0r - m0)));
        }
    }

    // 撞上的温度：取 CPU-P / CPU-E / GPU 里最高的那个，回答「它在为谁转」
    double hotT = NAN;
    const char *hotName = "SoC";
    {
        double cands[3] = { s.temps.cpuP, s.temps.cpuE, s.temps.gpu };
        const char *names[3] = { "CPU-P", "CPU-E", "GPU" };
        for (int i = 0; i < 3; i++) {
            if (isnan(cands[i])) continue;
            if (isnan(hotT) || cands[i] > hotT) { hotT = cands[i]; hotName = names[i]; }
        }
    }

    // ---------- 无风扇：保留「风扇」页，明确告知本机无风扇，不画任何读数/调速 ----------
    if (fans.count <= 0) {
        for (int i = 0; i < 3; i++) _fanModeRects[i] = NSZeroRect;
        for (int i = 0; i < 4; i++) {
            _fanQuickRects[i] = NSZeroRect;
            _fanPresetRects[i] = NSZeroRect;
        }
        _fanSliderRect = NSZeroRect;
        _fanCurvePlotRect = NSZeroRect;
        _fanInstallRect = NSZeroRect;
        _fanHandbackRect = NSZeroRect;
        _fanSliderDragging = NO;
        _fanDragPointIndex = -1;

        const CGFloat cardH = 104;
        if (draw) {
            MGDrawCard(NSMakeRect(x0, y, cw, cardH));
            CGFloat cy = y + kMGCardPad;
            MGDrawText(@"风扇", NSMakeRect(x0 + kMGCardPad, cy, innerW * 0.6, 14), 10.5,
                       secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
            NSString *badge = @"无风扇";
            NSColor *bc = MGTertiary();
            CGFloat bw = MGTextWidth(badge, 9.5, NSFontWeightMedium, NO) + 14;
            NSRect br = NSMakeRect(x0 + cw - kMGCardPad - bw, cy + 1, bw, 14);
            NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:br xRadius:7 yRadius:7];
            [[bc colorWithAlphaComponent:0.14] setFill];
            [bp fill];
            MGDrawText(badge, NSMakeRect(br.origin.x, br.origin.y + 1, bw, 12), 9.5, bc,
                       NSFontWeightMedium, NSTextAlignmentCenter, NO);

            cy += 28;
            MGDrawText(@"本机无风扇", NSMakeRect(x0 + kMGCardPad, cy, innerW, 18), 13,
                       primary, NSFontWeightSemibold, NSTextAlignmentLeft, NO);
            cy += 24;
            MGDrawText(@"这台 Mac 没有检测到物理风扇（如 MacBook Air）。",
                       NSMakeRect(x0 + kMGCardPad, cy, innerW, 13), 9.5,
                       tertiary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
            MGDrawText(@"因此这里没有转速、温度或调速信息。",
                       NSMakeRect(x0 + kMGCardPad, cy + 15, innerW, 13), 9.5,
                       tertiary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
        }
        return y + cardH;
    }

    // ---------- 主卡：转速 + 量程 + 撞上的温度 ----------
    {
        NSString *key = @"fan.main";
        const CGFloat titleH = 16, bigH = 48, sparkH = 26, barH = 6, noteH = 13;   // bigH=48 是给左侧 48px 风扇盘留的
        CGFloat extra = [self hoverExtraForCard:key cells:6];
        CGFloat cardH = kMGCardPad + titleH + bigH + 6 + sparkH + 8 + barH + 6 + noteH + kMGCardPad + extra;

        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentSystem()];
        CGFloat cy = cardTop + kMGCardPad;

        double rpm = fans.fan[0].actualRPM;
        double lo  = fans.fan[0].minRPM;
        double hi  = fans.fan[0].maxRPM;
        double frac = fanFrac;

        if (draw) {
            // 标题行 + 右侧模式徽章
            NSString *title = (fans.count > 1)
                ? [NSString stringWithFormat:@"系统散热 · %d 个风扇", fans.count]
                : @"系统散热";
            MGDrawText(title, NSMakeRect(x0 + kMGCardPad, cy, innerW * 0.6, 14), 10.5,
                       secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);

            BOOL forced = NO;
            for (int i = 0; i < fans.count; i++) {
                if (fans.fan[i].hwMode == 1) forced = YES;
            }
            NSString *badge = forced ? @"已被接管" : @"系统自动";
            NSColor *badgeColor = forced ? MGAccentWarm() : MGAccentSystem();
            CGFloat bw = MGTextWidth(badge, 9.5, NSFontWeightMedium, NO) + 14;
            NSRect br = NSMakeRect(x0 + cw - kMGCardPad - bw, cy + 1, bw, 14);
            NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:br xRadius:7 yRadius:7];
            [[badgeColor colorWithAlphaComponent:0.16] setFill];
            [bp fill];
            MGDrawText(badge, NSMakeRect(br.origin.x, br.origin.y + 1, bw, 12), 9.5,
                       badgeColor, NSFontWeightMedium, NSTextAlignmentCenter, NO);

            // 左边 48px 风扇盘（叶片随 RPM 真转，外圈弧是量程占比）+ 大字转速 + 右侧温度
            cy += titleH;
            NSColor *ringColor = isnan(hotT) ? MGAccentSystem() : MGTempColor(hotT);
            CGFloat angle0 = _fanAngle[0];
            const char *angEnv = getenv("MG_RENDER_FAN_ANGLE");   // 离屏核对叶片角度用
            if (angEnv && angEnv[0]) angle0 = (CGFloat)atof(angEnv);
            MGDrawFanDisc(NSMakeRect(x0 + kMGCardPad, cy, 48, 48), angle0, frac, ringColor);

            CGFloat tx = x0 + kMGCardPad + 48 + 6;
            NSString *rpmStr = isnan(rpm) ? @"—" : [NSString stringWithFormat:@"%.0f", rpm];
            MGDrawText(rpmStr, NSMakeRect(tx, cy + 9, 130, 28), 24, primary,
                       NSFontWeightSemibold, NSTextAlignmentLeft, NO);
            CGFloat rpmW = MGTextWidth(rpmStr, 24, NSFontWeightSemibold, NO);
            MGDrawText(@"RPM", NSMakeRect(tx + rpmW + 4, cy + 25, 40, 13), 10,
                       tertiary, NSFontWeightRegular, NSTextAlignmentLeft, NO);

            if (!isnan(hotT)) {
                MGDrawText([NSString stringWithFormat:@"%.1f °C", hotT],
                           NSMakeRect(x0 + cw - kMGCardPad - 90, cy + 7, 90, 20), 17,
                           MGTempColor(hotT), NSFontWeightSemibold, NSTextAlignmentRight, NO);
                MGDrawText([NSString stringWithUTF8String:hotName],
                           NSMakeRect(x0 + cw - kMGCardPad - 90, cy + 27, 90, 11), 9.5,
                           tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
            }

            // 转速趋势（用的历史数组与其它页一样由宿主回灌）
            cy += bigH + 6;
            if (self.fanHistory.count >= 2) {
                MGDrawSparkline(self.fanHistory, NSMakeRect(x0 + kMGCardPad, cy, innerW, sparkH),
                                MGAccentSystem());
            } else {
                MGDrawText(@"采样中…", NSMakeRect(x0 + kMGCardPad, cy + 6, innerW, 13), 9.5,
                           tertiary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }

            // 量程条：从物理下限到上限，标记当前所在百分比
            cy += sparkH + 8;
            MGDrawBar(NSMakeRect(x0 + kMGCardPad, cy, innerW, barH), frac, MGAccentSystem());

            cy += barH + 6;
            NSString *range = (isnan(lo) || isnan(hi))
                ? @"量程读数不可用"
                : [NSString stringWithFormat:@"量程 %.0f – %.0f RPM · %.0f%%", lo, hi, frac * 100.0];
            MGDrawText(range, NSMakeRect(x0 + kMGCardPad, cy, innerW * 0.62, 12), 9.5,
                       tertiary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
            if (!isnan(fans.fan[0].targetRPM)) {
                MGDrawText([NSString stringWithFormat:@"目标 %.0f", fans.fan[0].targetRPM],
                           NSMakeRect(x0 + kMGCardPad + innerW * 0.55, cy, innerW * 0.45, 12), 9.5,
                           tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
            }
        }

        if ([self isCardHovered:key] && draw) {
            NSArray *cells = @[
                @[@"风扇数", [NSString stringWithFormat:@"%d", fans.count]],
                @[@"当前", isnan(rpm) ? @"—" : [NSString stringWithFormat:@"%.0f RPM", rpm]],
                @[@"目标", isnan(fans.fan[0].targetRPM) ? @"—"
                    : [NSString stringWithFormat:@"%.0f RPM", fans.fan[0].targetRPM]],
                @[@"下限 / 上限", (isnan(lo) || isnan(hi)) ? @"—"
                    : [NSString stringWithFormat:@"%.0f / %.0f RPM", lo, hi]],
                @[@"SMC 模式", fans.fan[0].hwMode < 0 ? @"—"
                    : (fans.fan[0].hwMode == 1 ? @"1 已接管" : @"0 系统自动")],
                @[@"读自", @"F0Ac / F0Mn / F0Mx / F0Tg"],
            ];
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 多风扇：逐台一行（单风扇时省掉，别跟主卡重复） ----------
    if (fans.count > 1) {
        NSString *key = @"fan.list";
        const CGFloat rowH = 22;
        CGFloat cardH = kMGCardPad + rowH * fans.count + kMGCardPad;
        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentSystem()];

        if (draw) {
            CGFloat cy = cardTop + kMGCardPad;
            for (int i = 0; i < fans.count; i++) {
                double r = fans.fan[i].actualRPM;
                double m = fans.fan[i].minRPM, x = fans.fan[i].maxRPM;
                double fr = (!isnan(r) && !isnan(m) && !isnan(x) && x > m)
                          ? MAX(0.0, MIN(1.0, (r - m) / (x - m))) : 0;
                MGDrawFanMini(NSMakeRect(x0 + kMGCardPad, cy + 3, 16, 16), _fanAngle[i < kMGMaxFans ? i : 0]);
                MGDrawText([NSString stringWithFormat:@"风扇 %d", i + 1],
                           NSMakeRect(x0 + kMGCardPad + 20, cy + 4, 56, 13), 10,
                           secondary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
                MGDrawBar(NSMakeRect(x0 + kMGCardPad + 78, cy + 8, innerW - 166, 6), fr,
                          MGAccentSystem());
                MGDrawText(isnan(r) ? @"—" : [NSString stringWithFormat:@"%.0f RPM", r],
                           NSMakeRect(x0 + kMGCardPad + innerW - 84, cy + 3, 84, 13), 10,
                           primary, NSFontWeightMedium, NSTextAlignmentRight, NO);
                cy += rowH;
            }
        }
        y = cardTop + cardH + kMGGap;
    }

    // ---------- 谁在拉高转速 ----------
    {
        NSString *key = @"fan.heat";
        const CGFloat titleH = 16, rowH = 20;
        CGFloat extra = [self hoverExtraForCard:key cells:3];
        CGFloat cardH = kMGCardPad + titleH + rowH * 3 + 8 + 13 + kMGCardPad + extra;
        CGFloat cardTop = y;
        if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
        [self registerCard:key rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentWarm()];
        CGFloat cy = cardTop + kMGCardPad;

        if (draw) {
            MGDrawText(@"谁在拉高转速", NSMakeRect(x0 + kMGCardPad, cy, innerW * 0.7, 14), 10.5,
                       secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
            NSString *hint = @"温度越高，系统越舍不得降速";
            MGDrawText(hint, NSMakeRect(x0 + kMGCardPad + innerW * 0.5, cy + 1, innerW * 0.5, 12), 9,
                       tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);
            cy += titleH;

            struct { const char *name; double t; } rows[3] = {
                {"CPU-P", s.temps.cpuP}, {"CPU-E", s.temps.cpuE}, {"GPU", s.temps.gpu},
            };
            for (int i = 0; i < 3; i++) {
                BOOL has = !isnan(rows[i].t);
                MGDrawText([NSString stringWithUTF8String:rows[i].name],
                           NSMakeRect(x0 + kMGCardPad, cy + 3, 52, 13), 10,
                           secondary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
                MGDrawBar(NSMakeRect(x0 + kMGCardPad + 54, cy + 7, innerW - 132, 6),
                          has ? MGFanHeatFrac(rows[i].t) : 0,
                          has ? MGTempColor(rows[i].t) : MGTertiary());
                MGDrawText(has ? [NSString stringWithFormat:@"%.1f °C", rows[i].t] : @"—",
                           NSMakeRect(x0 + kMGCardPad + innerW - 72, cy + 2, 72, 13), 10,
                           has ? primary : tertiary, NSFontWeightMedium,
                           NSTextAlignmentRight, NO);
                cy += rowH;
            }

            cy += 8;
            if (!isnan(hotT)) {
                NSString *line = [NSString stringWithFormat:@"当前热源 %@ %.1f °C%@",
                                  [NSString stringWithUTF8String:hotName], hotT,
                                  fans.count > 0
                                    ? [NSString stringWithFormat:@" · 风扇在量程 %.0f%%", fanFrac * 100.0]
                                    : @""];
                MGDrawText(line, NSMakeRect(x0 + kMGCardPad, cy, innerW, 12), 9.5,
                           tertiary, NSFontWeightRegular, NSTextAlignmentLeft, NO);
            }
        }

        if ([self isCardHovered:key] && draw) {
            NSArray *cells = @[
                @[@"SoC 最高温", isnan(hotT) ? @"—" : [NSString stringWithFormat:@"%.1f °C", hotT]],
                @[@"热源", [NSString stringWithUTF8String:hotName]],
                @[@"整机功耗", MGWatts(s.power.systemLoadW)],
            ];
            [self drawDetailCells:cells bottom:cardTop + cardH - kMGCardPad
                               x0:x0 + kMGCardPad width:innerW alpha:_hoverDetailT];
        }

        y = cardTop + cardH + kMGGap;
    }

    // ---------- 调速 ----------
    {
        const CGFloat titleH = 16;
        BOOL avail = self.fanExecutorAvailable;
        NSInteger mode = self.fanMode;
        NSString *note = self.fanControlNote ?: @"";
        NSString *event = [MGFanControl shared].lastEventText;
        const CGFloat eventH = event.length ? 14 : 0;
        MGFanControl *fc = [MGFanControl shared];

        _fanModeRects[0] = _fanModeRects[1] = _fanModeRects[2] = NSZeroRect;
        for (int i = 0; i < 4; i++) {
            _fanQuickRects[i] = NSZeroRect;
            _fanPresetRects[i] = NSZeroRect;
        }
        _fanCurvePlotRect = NSZeroRect;
        _fanSliderRect = NSZeroRect;
        _fanInstallRect = NSZeroRect;
        _fanHandbackRect = NSZeroRect;
        _fanSliderDragging = _fanSliderDragging && avail && mode == 1;
        if (_fanDragPointIndex >= 0 && !(avail && mode == 2)) _fanDragPointIndex = -1;

        if (!avail) {
            // 还没装特权组件：只剩一按钮，不画假控件
            const CGFloat bodyH = 30, btnH = 26, noteH = note.length ? 14 : 0;
            CGFloat cardH = kMGCardPad + titleH + bodyH + 6 + btnH
                          + (noteH ? 4 + noteH : 0) + eventH + kMGCardPad;
            CGFloat cardTop = y;
            if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
            [self registerCard:@"fan.control" rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentSystem()];
            CGFloat cy = cardTop + kMGCardPad;
            NSRect install = NSMakeRect(x0 + kMGCardPad, cy + titleH + bodyH + 6, innerW, btnH);
            _fanInstallRect = install;

            if (draw) {
                MGDrawText(@"调速", NSMakeRect(x0 + kMGCardPad, cy, innerW * 0.6, 14), 10.5,
                           secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
                NSString *badge = @"未安装组件";
                NSColor *bc = MGTertiary();
                CGFloat bw = MGTextWidth(badge, 9.5, NSFontWeightMedium, NO) + 14;
                NSRect br = NSMakeRect(x0 + cw - kMGCardPad - bw, cy + 1, bw, 14);
                NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:br xRadius:7 yRadius:7];
                [[bc colorWithAlphaComponent:0.14] setFill];
                [bp fill];
                MGDrawText(badge, NSMakeRect(br.origin.x, br.origin.y + 1, bw, 12), 9.5, bc,
                           NSFontWeightMedium, NSTextAlignmentCenter, NO);

                cy += titleH;
                MGDrawText(@"装一次特权组件（需要管理员密码），即可手动定速与温控曲线。",
                           NSMakeRect(x0 + kMGCardPad, cy, innerW, 13), 9.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);
                MGDrawText(@"写入按每台风扇量程钳制，App 退出自动交还系统。",
                           NSMakeRect(x0 + kMGCardPad, cy + 14, innerW, 13), 9.5, tertiary,
                           NSFontWeightRegular, NSTextAlignmentLeft, NO);

                // 按钮
                NSBezierPath *btn = [NSBezierPath bezierPathWithRoundedRect:install xRadius:8 yRadius:8];
                [[MGAccentSystem() colorWithAlphaComponent:self.fanInstalling ? 0.08 : 0.16] setFill];
                [btn fill];
                [[MGAccentSystem() colorWithAlphaComponent:self.fanInstalling ? 0.2 : 0.42] setStroke];
                btn.lineWidth = 1;
                [btn stroke];
                MGDrawText(self.fanInstalling ? @"正在安装…" : @"安装调速组件",
                           NSMakeRect(install.origin.x, install.origin.y + 5, install.size.width, 16), 10.5,
                           self.fanInstalling ? tertiary : MGAccentSystem(),
                           NSFontWeightSemibold, NSTextAlignmentCenter, NO);

                if (note.length) {
                    MGDrawText(note, NSMakeRect(x0 + kMGCardPad, cy + bodyH + 6 + btnH + 4, innerW, 12), 9,
                               MGAccentWarm(), NSFontWeightRegular, NSTextAlignmentLeft, NO);
                }
                if (event.length) {
                    MGDrawText([@"最近 · " stringByAppendingString:event],
                               NSMakeRect(x0 + kMGCardPad, cy + bodyH + 6 + btnH + (noteH ? 4 + noteH : 0), innerW, 12), 9,
                               MGAccentWarm(), NSFontWeightRegular, NSTextAlignmentLeft, NO);
                }
            }
            y = cardTop + cardH + kMGGap;
        } else {
            // 已解锁：三档模式 + 手动滑块/快捷档 或 温控曲线（4 预设 + 可拖节点）+ 一键交还
            const CGFloat segH = 24;
            BOOL isManual = (mode == 1);
            BOOL isCurve = (mode == 2);
            const CGFloat bodyH = isManual ? 74 : (isCurve ? 184 : 30);
            BOOL showHandback = (mode != 0);
            const CGFloat btnH = 24;
            const CGFloat noteH = note.length ? 14 : 0;
            CGFloat cardH = kMGCardPad + titleH + 6 + segH + 8 + bodyH
                          + (showHandback ? 8 + btnH : 0) + noteH + eventH + kMGCardPad;
            CGFloat cardTop = y;
            if (draw) MGDrawCard(NSMakeRect(x0, cardTop, cw, cardH));
            [self registerCard:@"fan.control" rect:NSMakeRect(x0, cardTop, cw, cardH) tint:MGAccentSystem()];
            CGFloat cy = cardTop + kMGCardPad;

            // 档位矩形：量高度那次也要算，鼠标命中才准
            CGFloat segW = (innerW - 4) / 3.0;
            for (int i = 0; i < 3; i++) {
                _fanModeRects[i] = NSMakeRect(x0 + kMGCardPad + i * (segW + 2),
                                              cy + titleH + 6, segW, segH);
            }
            CGFloat bodyTop = cy + titleH + 6 + segH + 8;
            CGFloat qGap = 6;
            CGFloat qW = (innerW - qGap * 3) / 4.0;
            CGFloat pW = (innerW - 76 - qGap * 3) / 4.0;
            if (isManual) {
                _fanSliderRect = NSMakeRect(x0 + kMGCardPad, bodyTop + 26, innerW, 16);
                for (int i = 0; i < 4; i++) {
                    _fanQuickRects[i] = NSMakeRect(x0 + kMGCardPad + (qW + qGap) * i,
                                                   bodyTop + 46, qW, 24);
                }
            }
            if (isCurve) {
                for (int i = 0; i < 4; i++) {
                    _fanPresetRects[i] = NSMakeRect(x0 + kMGCardPad + (pW + qGap) * i,
                                                    bodyTop, pW, 22);
                }
                NSRect plotBox = NSMakeRect(x0 + kMGCardPad, bodyTop + 30, innerW, 134);
                CGFloat padL = 28, padR = 10, padT = 10, padB = 18;
                _fanCurvePlotRect = NSMakeRect(plotBox.origin.x + padL, plotBox.origin.y + padT,
                                               plotBox.size.width - padL - padR,
                                               plotBox.size.height - padT - padB);
            }
            if (showHandback) {
                _fanHandbackRect = NSMakeRect(x0 + kMGCardPad,
                                              bodyTop + bodyH + 8, innerW, btnH);
            }

            if (draw) {
                NSString *modeName = (mode == 0) ? @"系统自动" : (isManual ? @"手动定速" : @"温控曲线");
                NSColor *modeColor = (mode == 0) ? MGAccentSystem() : MGAccentWarm();
                MGDrawText(@"调速", NSMakeRect(x0 + kMGCardPad, cy, innerW * 0.6, 14), 10.5,
                           secondary, NSFontWeightMedium, NSTextAlignmentLeft, NO);
                CGFloat bw = MGTextWidth(modeName, 9.5, NSFontWeightMedium, NO) + 14;
                NSRect br = NSMakeRect(x0 + cw - kMGCardPad - bw, cy + 1, bw, 14);
                NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:br xRadius:7 yRadius:7];
                [[modeColor colorWithAlphaComponent:0.16] setFill];
                [bp fill];
                MGDrawText(modeName, NSMakeRect(br.origin.x, br.origin.y + 1, bw, 12), 9.5,
                           modeColor, NSFontWeightMedium, NSTextAlignmentCenter, NO);

                // 三档分段控件
                NSArray<NSString *> *titles = @[@"系统自动", @"手动定速", @"温控曲线"];
                for (int i = 0; i < 3; i++) {
                    NSRect r = _fanModeRects[i];
                    BOOL sel = ((NSInteger)i == mode);
                    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:7 yRadius:7];
                    if (sel) {
                        [[MGAccentSystem() colorWithAlphaComponent:0.18] setFill];
                        [p fill];
                        [[MGAccentSystem() colorWithAlphaComponent:0.5] setStroke];
                        p.lineWidth = 1;
                        [p stroke];
                    } else {
                        [[[NSColor labelColor] colorWithAlphaComponent:0.05] setFill];
                        [p fill];
                    }
                    MGDrawText(titles[i], NSMakeRect(r.origin.x, r.origin.y + 5, r.size.width, 14), 10,
                               sel ? primary : secondary,
                               sel ? NSFontWeightSemibold : NSFontWeightRegular,
                               NSTextAlignmentCenter, NO);
                }

                // 当前热源最高温 + 控制温（SoC 均温 EMA 平滑后驱动曲线）
                double hot = NAN;
                {
                    double cands[3] = { s.temps.cpuP, s.temps.cpuE, s.temps.gpu };
                    for (int i = 0; i < 3; i++) {
                        if (isnan(cands[i])) continue;
                        if (isnan(hot) || cands[i] > hot) hot = cands[i];
                    }
                }
                double ctrlTemp = fc.controlTemp;
                if (isnan(ctrlTemp)) ctrlTemp = hot;
                double pct = 0;
                if (isManual) pct = [MGFanControl clampPercent:self.fanManualPercent];
                else if (isCurve && !isnan(ctrlTemp)) pct = [fc curvePercentForTemperature:ctrlTemp];

                if (mode == 0) {
                    MGDrawText(@"由 macOS 自动调节转速，本 App 不写任何 SMC 键。",
                               NSMakeRect(x0 + kMGCardPad, bodyTop, innerW, 13), 9.5, tertiary,
                               NSFontWeightRegular, NSTextAlignmentLeft, NO);
                    MGDrawText(@"切到手动定速或温控曲线，才会接管并写 F*Md / F*Tg。",
                               NSMakeRect(x0 + kMGCardPad, bodyTop + 14, innerW, 13), 9.5, tertiary,
                               NSFontWeightRegular, NSTextAlignmentLeft, NO);
                } else if (isManual) {
                    // 大字百分比 + 右侧预计转速
                    NSString *pctStr = [NSString stringWithFormat:@"%.0f%%", pct];
                    MGDrawText(pctStr, NSMakeRect(x0 + kMGCardPad, bodyTop, 80, 22), 18, primary,
                               NSFontWeightSemibold, NSTextAlignmentLeft, NO);
                    double rpm0 = fans.count > 0 ? [MGFanControl rpmForPercent:pct
                                                                         minRPM:fans.fan[0].minRPM
                                                                         maxRPM:fans.fan[0].maxRPM] : NAN;
                    NSString *preview = isnan(rpm0) ? @""
                        : [NSString stringWithFormat:@"≈ %.0f RPM%@", rpm0,
                           fans.count > 1 ? [NSString stringWithFormat:@" · %d 台风扇", fans.count] : @""];
                    MGDrawText(preview, NSMakeRect(x0 + kMGCardPad + innerW * 0.35, bodyTop + 6, innerW * 0.65, 13), 9.5,
                               tertiary, NSFontWeightRegular, NSTextAlignmentRight, NO);

                    // 滑块
                    NSRect tr = NSMakeRect(_fanSliderRect.origin.x, _fanSliderRect.origin.y + 5,
                                           _fanSliderRect.size.width, 6);
                    NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:tr xRadius:3 yRadius:3];
                    [[[NSColor labelColor] colorWithAlphaComponent:0.12] setFill];
                    [track fill];
                    CGFloat fillW = tr.size.width * pct / 100.0;
                    if (fillW > 0.5) {
                        NSRect fr = NSMakeRect(tr.origin.x, tr.origin.y, MAX(6.0, fillW), 6);
                        NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:fr xRadius:3 yRadius:3];
                        [MGAccentSystem() setFill];
                        [fp fill];
                    }
                    CGFloat tx = tr.origin.x + tr.size.width * pct / 100.0;
                    NSRect thumb = NSMakeRect(tx - 6, _fanSliderRect.origin.y + 2, 12, 12);
                    NSBezierPath *tp = [NSBezierPath bezierPathWithOvalInRect:thumb];
                    [[NSColor windowBackgroundColor] setFill];
                    [tp fill];
                    tp.lineWidth = 2;
                    [MGAccentSystem() setStroke];
                    [tp stroke];

                    // 4 个快捷档位（朋友版 UI：25 / 50 / 75 / 100%）
                    const double quicks[4] = {25, 50, 75, 100};
                    for (int i = 0; i < 4; i++) {
                        NSRect r = _fanQuickRects[i];
                        BOOL active = fabs(pct - quicks[i]) < 1.0;
                        NSBezierPath *qp = [NSBezierPath bezierPathWithRoundedRect:r xRadius:6 yRadius:6];
                        if (active) {
                            [[MGAccentSystem() colorWithAlphaComponent:0.22] setFill];
                            [qp fill];
                            [[MGAccentSystem() colorWithAlphaComponent:0.55] setStroke];
                            qp.lineWidth = 1;
                            [qp stroke];
                        } else {
                            [[[NSColor labelColor] colorWithAlphaComponent:0.05] setFill];
                            [qp fill];
                        }
                        MGDrawText([NSString stringWithFormat:@"%.0f%%", quicks[i]],
                                   NSMakeRect(r.origin.x, r.origin.y + 4, r.size.width, 15), 10,
                                   active ? primary : secondary,
                                   active ? NSFontWeightSemibold : NSFontWeightMedium,
                                   NSTextAlignmentCenter, YES);
                    }
                } else {
                    // ===== 温控曲线（朋友版 UI）：4 套预设 + 可拖动 5 点曲线 =====
                    NSInteger activePreset = [fc matchedPresetIndex];
                    for (int i = 0; i < 4; i++) {
                        NSRect r = _fanPresetRects[i];
                        BOOL active = (activePreset == i);
                        NSBezierPath *pp = [NSBezierPath bezierPathWithRoundedRect:r xRadius:6 yRadius:6];
                        if (active) {
                            [[MGAccentSystem() colorWithAlphaComponent:0.22] setFill];
                            [pp fill];
                            [[MGAccentSystem() colorWithAlphaComponent:0.75] setStroke];
                            pp.lineWidth = 1;
                            [pp stroke];
                        } else {
                            [[[NSColor labelColor] colorWithAlphaComponent:0.05] setFill];
                            [pp fill];
                        }
                        MGDrawText([MGFanControl titleForPreset:(MGFanPreset)i],
                                   NSMakeRect(r.origin.x, r.origin.y + 3, r.size.width, 15), 10,
                                   active ? primary : secondary,
                                   active ? NSFontWeightSemibold : NSFontWeightMedium,
                                   NSTextAlignmentCenter, NO);
                    }
                    if (!isnan(ctrlTemp)) {
                        MGDrawText([NSString stringWithFormat:@"目标 %.0f%%", pct],
                                   NSMakeRect(x0 + kMGCardPad + innerW - 72, bodyTop + 3, 72, 15), 10,
                                   MGAccentSystem(), NSFontWeightSemibold, NSTextAlignmentRight, YES);
                    }

                    NSRect plotBox = NSMakeRect(x0 + kMGCardPad, bodyTop + 30, innerW, 134);
                    NSBezierPath *boxP = [NSBezierPath bezierPathWithRoundedRect:plotBox xRadius:8 yRadius:8];
                    [[[NSColor labelColor] colorWithAlphaComponent:0.05] setFill];
                    [boxP fill];

                    CGFloat px = _fanCurvePlotRect.origin.x;
                    CGFloat py = _fanCurvePlotRect.origin.y;
                    CGFloat pw = _fanCurvePlotRect.size.width;
                    CGFloat ph = _fanCurvePlotRect.size.height;

                    // 网格与刻度
                    NSColor *gridC = [[NSColor labelColor] colorWithAlphaComponent:0.10];
                    for (int g = 0; g <= 4; g++) {
                        double gpct = g * 25.0;
                        CGFloat gy = py + ph * (1.0 - gpct / 100.0);
                        [gridC setFill];
                        NSRectFill(NSMakeRect(px, gy, pw, 0.7));
                        MGDrawText([NSString stringWithFormat:@"%.0f", gpct],
                                   NSMakeRect(plotBox.origin.x + 2, gy - 6, 22, 11), 8.5, tertiary,
                                   NSFontWeightRegular, NSTextAlignmentRight, YES);
                    }
                    double ticksT[5] = {40, 55, 70, 85, 100};
                    for (int g = 0; g < 5; g++) {
                        CGFloat gx = px + pw * ((ticksT[g] - kFanCurveMinT) / (kFanCurveMaxT - kFanCurveMinT));
                        [gridC setFill];
                        NSRectFill(NSMakeRect(gx, py, 0.7, ph));
                        MGDrawText([NSString stringWithFormat:@"%.0f°", ticksT[g]],
                                   NSMakeRect(gx - 14, py + ph + 3, 28, 11), 8.5, tertiary,
                                   NSFontWeightRegular, NSTextAlignmentCenter, YES);
                    }

                    // 曲线折线 + 填充
                    NSBezierPath *line = [NSBezierPath bezierPath];
                    MGFanCurvePoint p0 = [fc curvePointAtIndex:0];
                    [line moveToPoint:NSMakePoint(px, py + ph * (1.0 - p0.percent / 100.0))];
                    for (NSInteger i = 0; i < kMGFanCurvePoints; i++) {
                        MGFanCurvePoint pt = [fc curvePointAtIndex:i];
                        CGFloat cxp = px + pw * ((pt.temp - kFanCurveMinT) / (kFanCurveMaxT - kFanCurveMinT));
                        CGFloat cyp = py + ph * (1.0 - pt.percent / 100.0);
                        [line lineToPoint:NSMakePoint(cxp, cyp)];
                    }
                    MGFanCurvePoint pLast = [fc curvePointAtIndex:kMGFanCurvePoints - 1];
                    [line lineToPoint:NSMakePoint(px + pw, py + ph * (1.0 - pLast.percent / 100.0))];

                    NSBezierPath *fill = [line copy];
                    [fill lineToPoint:NSMakePoint(px + pw, py + ph)];
                    [fill lineToPoint:NSMakePoint(px, py + ph)];
                    [fill closePath];
                    [[MGAccentSystem() colorWithAlphaComponent:0.18] setFill];
                    [fill fill];

                    [MGAccentSystem() setStroke];
                    line.lineWidth = 2.0;
                    line.lineJoinStyle = NSLineJoinStyleRound;
                    [line stroke];

                    // 实时控制温度竖线与圆点
                    if (!isnan(ctrlTemp)) {
                        double ct = fmax(kFanCurveMinT, fmin(kFanCurveMaxT, ctrlTemp));
                        double cp = [fc curvePercentForTemperature:ctrlTemp];
                        CGFloat lx = px + pw * ((ct - kFanCurveMinT) / (kFanCurveMaxT - kFanCurveMinT));
                        CGFloat ly = py + ph * (1.0 - cp / 100.0);
                        NSBezierPath *vl = [NSBezierPath bezierPath];
                        [vl moveToPoint:NSMakePoint(lx, py)];
                        [vl lineToPoint:NSMakePoint(lx, py + ph)];
                        CGFloat dash[2] = {3, 3};
                        [vl setLineDash:dash count:2 phase:0];
                        [[MGAccentWarm() colorWithAlphaComponent:0.75] setStroke];
                        vl.lineWidth = 1.0;
                        [vl stroke];
                        MGDrawDot(NSMakePoint(lx, ly), 3.8, MGAccentWarm());
                    }

                    // 5 个可拖拽控制节点
                    for (NSInteger i = 0; i < kMGFanCurvePoints; i++) {
                        MGFanCurvePoint pt = [fc curvePointAtIndex:i];
                        CGFloat cxp = px + pw * ((pt.temp - kFanCurveMinT) / (kFanCurveMaxT - kFanCurveMinT));
                        CGFloat cyp = py + ph * (1.0 - pt.percent / 100.0);
                        BOOL active = (_fanDragPointIndex == i);
                        CGFloat rad = active ? 6.0 : 4.5;
                        NSBezierPath *np = [NSBezierPath bezierPathWithOvalInRect:
                                            NSMakeRect(cxp - rad, cyp - rad, rad * 2, rad * 2)];
                        [[NSColor windowBackgroundColor] setFill];
                        [np fill];
                        [MGAccentSystem() setStroke];
                        np.lineWidth = active ? 2.5 : 1.8;
                        [np stroke];

                        if (active) {
                            NSString *tip = [NSString stringWithFormat:@"%.0f°C → %.0f%%", pt.temp, pt.percent];
                            CGFloat tw = MGTextWidth(tip, 9.5, NSFontWeightSemibold, YES) + 10;
                            CGFloat tx = fmax(px, fmin(px + pw - tw, cxp - tw / 2));
                            CGFloat ty = fmax(py + 2, cyp - 22);
                            NSRect tipR = NSMakeRect(tx, ty, tw, 16);
                            NSBezierPath *tipP = [NSBezierPath bezierPathWithRoundedRect:tipR xRadius:4 yRadius:4];
                            [[NSColor controlBackgroundColor] setFill];
                            [tipP fill];
                            MGDrawText(tip, NSMakeRect(tx, ty + 2, tw, 13), 9.5, primary,
                                       NSFontWeightSemibold, NSTextAlignmentCenter, YES);
                        }
                    }

                    MGDrawText(@"拖动圆点自定义曲线 · 平滑均温缓升缓降（≥ 95°C 系统接管）",
                               NSMakeRect(x0 + kMGCardPad, bodyTop + 168, innerW, 13), 9, tertiary,
                               NSFontWeightRegular, NSTextAlignmentLeft, NO);
                }

                // 一键交还
                if (showHandback) {
                    NSRect r = _fanHandbackRect;
                    NSBezierPath *btn = [NSBezierPath bezierPathWithRoundedRect:r xRadius:8 yRadius:8];
                    [[[NSColor labelColor] colorWithAlphaComponent:0.06] setFill];
                    [btn fill];
                    [[[NSColor labelColor] colorWithAlphaComponent:0.14] setStroke];
                    btn.lineWidth = 1;
                    [btn stroke];
                    MGDrawText(@"恢复系统控制", NSMakeRect(r.origin.x, r.origin.y + 5, r.size.width, 15), 10,
                               secondary, NSFontWeightMedium, NSTextAlignmentCenter, NO);
                }

                CGFloat noteY = bodyTop + bodyH + (showHandback ? 8 + btnH : 0);
                if (note.length) {
                    MGDrawText(note, NSMakeRect(x0 + kMGCardPad, noteY, innerW, 12), 9,
                               MGAccentWarm(), NSFontWeightRegular, NSTextAlignmentLeft, NO);
                    noteY += noteH;
                }
                if (event.length) {
                    MGDrawText([@"最近 · " stringByAppendingString:event],
                               NSMakeRect(x0 + kMGCardPad, noteY, innerW, 12), 9,
                               MGAccentWarm(), NSFontWeightRegular, NSTextAlignmentLeft, NO);
                }
            }
            y = cardTop + cardH + kMGGap;
        }
    }

    return y;
}

@end