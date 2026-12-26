//
//  MGMenuPanel.m
//  MonitorGent
//
//  自绘右键面板的视图实现，视觉语言对齐 ClearGent：
//  深色渐变卡片、圆角 13、细描边、行悬停药丸 + 左侧强调色短线、SF Symbol 图标。
//

#import "MGMenuPanel.h"

static NSColor *MGAccentBlue(void) {
    return [NSColor colorWithSRGBRed:0x5B / 255.0 green:0x8C / 255.0 blue:1.0 alpha:1.0];
}

static NSColor *MGAccentOrange(void) {
    return [NSColor colorWithSRGBRed:1.0 green:0x6B / 255.0 blue:0x45 / 255.0 alpha:1.0];
}

static NSColor *MGAccentTeal(void) {
    return [NSColor colorWithSRGBRed:0x35 / 255.0 green:0xD0 / 255.0 blue:0xBA / 255.0 alpha:1.0];
}

static NSColor *MGAccentYellow(void) {
    return [NSColor colorWithSRGBRed:1.0 green:0xB8 / 255.0 blue:0x3A / 255.0 alpha:1.0];
}

static NSColor *MGAccentRed(void) {
    return [NSColor colorWithSRGBRed:1.0 green:0x5A / 255.0 blue:0x52 / 255.0 alpha:1.0];
}

// SF Symbol 上色：NSImage 没有 contentTintColor，自己画一遍再用 SourceAtop 填色
static NSImage *MGSymbolImage(NSString *name, CGFloat pt, NSFontWeight weight, NSColor *color) {
    if (!name.length) return nil;
    NSImage *base = [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
    if (!base) return nil;
    NSImage *scaled = [base imageWithSymbolConfiguration:
        [NSImageSymbolConfiguration configurationWithPointSize:pt weight:weight]];
    if (!scaled) scaled = base;
    NSSize sz = scaled.size;
    return [NSImage imageWithSize:sz flipped:NO drawingHandler:^BOOL(NSRect r) {
        [scaled drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver
                 fraction:1.0 respectFlipped:YES hints:nil];
        [color set];
        NSRectFillUsingOperation(r, NSCompositingOperationSourceAtop);
        return YES;
    }];
}

#pragma mark - 无边框面板

@implementation MGMenuPanel
- (BOOL)canBecomeKeyWindow { return YES; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

#pragma mark - 卡片底

@implementation MGMenuCardView
- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:b xRadius:13 yRadius:13];

    NSGradient *fill = [[NSGradient alloc]
        initWithStartingColor:[NSColor colorWithSRGBRed:0.086 green:0.090 blue:0.106 alpha:1.0]
                  endingColor:[NSColor colorWithSRGBRed:0.043 green:0.047 blue:0.059 alpha:1.0]];
    [NSGraphicsContext saveGraphicsState];
    [card addClip];
    [fill drawFromPoint:NSMakePoint(NSMidX(b), NSMinY(b))
                toPoint:NSMakePoint(NSMidX(b), NSMaxY(b))
                options:0];
    [NSGraphicsContext restoreGraphicsState];

    [[[NSColor whiteColor] colorWithAlphaComponent:0.12] setStroke];
    card.lineWidth = 1.0;
    [card stroke];
}
@end

#pragma mark - 菜单行

@implementation MGMenuRowView {
    BOOL _hovered;
    NSTrackingArea *_tracking;
}

- (BOOL)isFlipped { return YES; }

- (void)setHoveredForTest:(BOOL)hovered {
    _hovered = hovered;
    [self setNeedsDisplay:YES];
}

- (void)setActive:(BOOL)active {
    _active = active;
    [self setNeedsDisplay:YES];
}

// 自定义属性改完都要重绘；否则在面板打开期间原地刷新（例如检查更新结果）不会立刻反映到界面
- (void)setTitle:(NSString *)title { if (_title != title) { _title = [title copy]; [self setNeedsDisplay:YES]; } }
- (void)setSymbol:(NSString *)symbol { if (_symbol != symbol) { _symbol = [symbol copy]; [self setNeedsDisplay:YES]; } }
- (void)setSymbolColor:(NSColor *)symbolColor { if (_symbolColor != symbolColor) { _symbolColor = [symbolColor copy]; [self setNeedsDisplay:YES]; } }
- (void)setDetail:(NSString *)detail { if (_detail != detail) { _detail = [detail copy]; [self setNeedsDisplay:YES]; } }
- (void)setDetailTone:(NSInteger)tone { if (_detailTone != tone) { _detailTone = tone; [self setNeedsDisplay:YES]; } }
- (void)setEnabled:(BOOL)enabled { if (_enabled != enabled) { _enabled = enabled; [self setNeedsDisplay:YES]; } }
- (void)setChecked:(BOOL)checked { if (_checked != checked) { _checked = checked; [self setNeedsDisplay:YES]; } }
- (void)setAccentDot:(BOOL)accentDot { if (_accentDot != accentDot) { _accentDot = accentDot; [self setNeedsDisplay:YES]; } }

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_tracking) [self removeTrackingArea:_tracking];
    _tracking = [[NSTrackingArea alloc] initWithRect:self.bounds
                                             options:(NSTrackingMouseEnteredAndExited |
                                                      NSTrackingActiveAlways |
                                                      NSTrackingInVisibleRect)
                                               owner:self
                                            userInfo:nil];
    [self addTrackingArea:_tracking];
}

- (void)mouseEntered:(NSEvent *)event {
    if (!self.enabled) return;
    _hovered = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseExited:(NSEvent *)event {
    _hovered = NO;
    [self setNeedsDisplay:YES];
}

- (void)mouseUp:(NSEvent *)event {
    if (!self.enabled) return;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (!NSPointInRect(p, self.bounds)) return;
    if (self.onActivate) self.onActivate();
}

- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = self.bounds;
    BOOL hot = (_hovered || _active) && self.enabled;
    NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 4, 1)
                                                        xRadius:7 yRadius:7];

    if (hot) {
        if (_active && !_hovered) {
            [[MGAccentBlue() colorWithAlphaComponent:0.16] setFill];
        } else {
            [[[NSColor whiteColor] colorWithAlphaComponent:0.085] setFill];
        }
        [pill fill];
    }

    NSColor *titleColor = self.enabled
        ? (hot && self.destructive ? MGAccentOrange()
                                   : [NSColor colorWithWhite:0.93 alpha:1.0])
        : [NSColor colorWithWhite:0.32 alpha:1.0];
    NSColor *iconColor = hot ? (self.destructive ? MGAccentOrange() : MGAccentBlue())
                             : [titleColor colorWithAlphaComponent:0.85];

    // 悬停时左侧一道强调色短线，沿用主界面「选中」的视觉语言
    if (hot) {
        NSRect bar = NSMakeRect(NSMinX(b) + 4, NSMidY(b) - 7, 2, 14);
        [(self.destructive ? MGAccentOrange() : MGAccentBlue()) setFill];
        [[NSBezierPath bezierPathWithRoundedRect:bar xRadius:1 yRadius:1] fill];
    }

    CGFloat titleX = 18;
    if (self.symbol.length) {
        NSImage *icon = MGSymbolImage(self.symbol, 12.5, NSFontWeightMedium,
                                      self.symbolColor ?: iconColor);
        if (icon) {
            NSSize is = icon.size;
            [icon drawInRect:NSMakeRect(16, NSMidY(b) - is.height / 2, is.width, is.height)
                    fromRect:NSZeroRect
                   operation:NSCompositingOperationSourceOver
                    fraction:1.0
              respectFlipped:YES
                       hints:nil];
        }
        titleX = 40;
    }

    NSDictionary *tAttrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium],
        NSForegroundColorAttributeName: titleColor,
    };
    NSString *title = self.title ?: @"";
    NSSize ts = [title sizeWithAttributes:tAttrs];
    [title drawAtPoint:NSMakePoint(titleX, NSMidY(b) - ts.height / 2) withAttributes:tAttrs];

    CGFloat rightX = NSMaxX(b) - 14;

    if (self.hasSubmenu) {
        NSImage *chev = MGSymbolImage(@"chevron.right", 9.5, NSFontWeightSemibold,
                                      [NSColor colorWithWhite:1.0 alpha:self.enabled ? 0.32 : 0.16]);
        if (chev) {
            NSSize cs = chev.size;
            [chev drawInRect:NSMakeRect(rightX - cs.width, NSMidY(b) - cs.height / 2, cs.width, cs.height)
                    fromRect:NSZeroRect
                   operation:NSCompositingOperationSourceOver
                    fraction:1.0
              respectFlipped:YES
                       hints:nil];
        }
        rightX -= 14;
    }

    if (self.showCheck) {
        if (self.checked) {
            NSImage *ck = MGSymbolImage(@"checkmark", 11.0, NSFontWeightSemibold,
                                        self.enabled ? MGAccentBlue()
                                                     : [MGAccentBlue() colorWithAlphaComponent:0.45]);
            if (ck) {
                NSSize cs = ck.size;
                [ck drawInRect:NSMakeRect(rightX - cs.width, NSMidY(b) - cs.height / 2, cs.width, cs.height)
                        fromRect:NSZeroRect
                       operation:NSCompositingOperationSourceOver
                        fraction:1.0
                  respectFlipped:YES
                           hints:nil];
            }
        }
        rightX -= 16;
    }

    if (self.accentDot && self.enabled) {
        const CGFloat r = 3.5;
        NSRect dot = NSMakeRect(rightX - r * 2, NSMidY(b) - r, r * 2, r * 2);
        [MGAccentOrange() setFill];
        [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
        rightX -= 14;
    }

    if (self.detail.length) {
        NSColor *dColor = [NSColor colorWithWhite:1.0 alpha:self.enabled ? 0.45 : 0.22];
        if (self.enabled) {
            switch (self.detailTone) {
                case 1: dColor = [NSColor colorWithSRGBRed:0.30 green:0.85 blue:0.55 alpha:1.0]; break;
                case 2: dColor = MGAccentOrange(); break;
                case 3: dColor = MGAccentRed(); break;
                default: break;
            }
        }
        NSDictionary *dAttrs = @{
            NSFontAttributeName:
                [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightRegular],
            NSForegroundColorAttributeName: dColor,
        };
        NSSize ds = [self.detail sizeWithAttributes:dAttrs];
        [self.detail drawAtPoint:NSMakePoint(rightX - ds.width, NSMidY(b) - ds.height / 2)
                  withAttributes:dAttrs];
    }
}
@end

#pragma mark - 分隔线

@implementation MGMenuSeparatorView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = NSInsetRect(self.bounds, 14, 0);
    [[[NSColor whiteColor] colorWithAlphaComponent:0.075] setFill];
    NSRectFill(NSMakeRect(NSMinX(b), NSMidY(b), b.size.width, 1));
}
@end

#pragma mark - 分组小标题 / 版本号

@implementation MGMenuSectionLabel
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = self.bounds;
    NSDictionary *attrs = @{
        NSFontAttributeName: [NSFont systemFontOfSize:10.5 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: self.centered
            ? [NSColor colorWithWhite:1.0 alpha:0.26]
            : [NSColor colorWithWhite:1.0 alpha:0.40],
    };
    NSString *t = self.text ?: @"";
    NSSize ts = [t sizeWithAttributes:attrs];
    CGFloat x = self.centered ? (NSMidX(b) - ts.width / 2) : (NSMinX(b) + 18);
    [t drawAtPoint:NSMakePoint(x, NSMidY(b) - ts.height / 2) withAttributes:attrs];
}
@end

#pragma mark - 顶部状态行

@implementation MGMenuHeaderView

- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    NSColor *tone = self.tone == 2 ? MGAccentRed()
                   : (self.tone == 1 ? MGAccentYellow() : MGAccentTeal());

    CGFloat dotR = 3.8;
    CGFloat dotCY = 14;
    NSRect dot = NSMakeRect(14, dotCY - dotR, dotR * 2, dotR * 2);
    NSBezierPath *dotPath = [NSBezierPath bezierPathWithOvalInRect:dot];

    NSShadow *glow = [[NSShadow alloc] init];
    glow.shadowColor = [tone colorWithAlphaComponent:0.55];
    glow.shadowBlurRadius = 4.0;
    glow.shadowOffset = NSMakeSize(0, 0);
    [NSGraphicsContext saveGraphicsState];
    [glow set];
    [tone setFill];
    [dotPath fill];
    [NSGraphicsContext restoreGraphicsState];

    NSString *t = self.text ?: @"";
    NSDictionary *attrs = @{
        NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:12.5 weight:NSFontWeightSemibold],
        NSForegroundColorAttributeName: [NSColor colorWithWhite:0.95 alpha:1.0],
    };
    NSSize ts = [t sizeWithAttributes:attrs];
    [t drawAtPoint:NSMakePoint(26, dotCY - ts.height / 2) withAttributes:attrs];

    if (self.subtitle.length) {
        NSDictionary *sAttrs = @{
            NSFontAttributeName: [NSFont systemFontOfSize:11.0 weight:NSFontWeightRegular],
            NSForegroundColorAttributeName: [tone colorWithAlphaComponent:0.92],
        };
        [self.subtitle drawAtPoint:NSMakePoint(26, 27) withAttributes:sAttrs];
    }
}

@end

#pragma mark - 离屏渲染（调试 / 截图）

int MGRenderMenuMockToPNG(const char *path, int kind) {
    const CGFloat W = (kind == 0) ? 276 : 250;
    const CGFloat H = (kind == 0) ? 432 : 404;
    MGMenuCardView *root = [[MGMenuCardView alloc] initWithFrame:NSMakeRect(0, 0, W, H)];
    __block CGFloat y = 10;

    if (kind == 0) {
        MGMenuHeaderView *h = [[MGMenuHeaderView alloc] initWithFrame:NSMakeRect(12, y, W - 24, 44)];
        h.text = @"21.3 W  ·  CPU 73°  ·  内存 69%";
        h.subtitle = @"内存压力正常 · 运行良好";
        h.tone = 0;
        [root addSubview:h];
        y += 44;
        [root addSubview:[[MGMenuSeparatorView alloc] initWithFrame:NSMakeRect(12, y, W - 24, 15)]];
        y += 15;

        void (^addRow)(NSString *, NSString *, NSString *, BOOL, BOOL, BOOL, BOOL, BOOL) =
        ^(NSString *title, NSString *sym, NSString *detail, BOOL sub, BOOL active, BOOL hover, BOOL enabled, BOOL destructive) {
            MGMenuRowView *r = [[MGMenuRowView alloc] initWithFrame:NSMakeRect(12, y, W - 24, 32)];
            r.title = title; r.symbol = sym; r.detail = detail;
            r.hasSubmenu = sub; r.active = active; r.enabled = enabled; r.destructive = destructive;
            if (hover) [r setHoveredForTest:YES];
            [root addSubview:r];
            y += 32;
        };
        addRow(@"打开面板", @"macwindow", nil, NO, NO, YES, YES, NO);
        MGMenuRowView *updRow = [[MGMenuRowView alloc] initWithFrame:NSMakeRect(12, y, W - 24, 32)];
        updRow.title = @"检查更新"; updRow.symbol = @"arrow.down.circle"; updRow.detail = @"发现 v0.27.0";
        updRow.enabled = YES; updRow.accentDot = YES;
        [root addSubview:updRow]; y += 32;
        [root addSubview:[[MGMenuSeparatorView alloc] initWithFrame:NSMakeRect(12, y, W - 24, 15)]];
        y += 15;
        addRow(@"菜单栏显示", @"menubar.rectangle", @"内存占用 %", YES, YES, NO, YES, NO);
        addRow(@"面板显示", @"rectangle.grid.1x2", @"7 页 · 玻璃", YES, NO, NO, YES, NO);
        addRow(@"历史与告警", @"clock.arrow.circlepath", @"记录 · 通知", YES, NO, NO, YES, NO);
        addRow(@"风扇诊断", @"fanblades", @"只读", YES, NO, NO, YES, NO);
        [root addSubview:[[MGMenuSeparatorView alloc] initWithFrame:NSMakeRect(12, y, W - 24, 15)]];
        y += 15;
        MGMenuRowView *autoRow = [[MGMenuRowView alloc] initWithFrame:NSMakeRect(12, y, W - 24, 32)];
        autoRow.title = @"开机自启"; autoRow.symbol = @"power.circle";
        autoRow.showCheck = YES; autoRow.checked = YES; autoRow.enabled = YES;
        [root addSubview:autoRow]; y += 32;
        addRow(@"在 Finder 中显示", @"folder", nil, NO, NO, NO, YES, NO);
        [root addSubview:[[MGMenuSeparatorView alloc] initWithFrame:NSMakeRect(12, y, W - 24, 15)]];
        y += 15;
        addRow(@"退出 MonitorGent", @"power", nil, NO, NO, NO, YES, YES);
        MGMenuSectionLabel *f = [[MGMenuSectionLabel alloc] initWithFrame:NSMakeRect(12, y, W - 24, 22)];
        f.text = @"MonitorGent 0.26.3"; f.centered = YES;
        [root addSubview:f];
    } else {
        CGFloat sec = 22;
        MGMenuSectionLabel *l = [[MGMenuSectionLabel alloc] initWithFrame:NSMakeRect(12, y, W - 24, sec)];
        l.text = @"主读数"; [root addSubview:l]; y += sec;
        NSArray *modes = @[@"内存占用 %", @"内存压力 %", @"整机功率", @"CPU 温度", @"仅图标", @"系统电量 %", @"硬件电量 %", @"风扇转速"];
        for (NSUInteger i = 0; i < modes.count; i++) {
            MGMenuRowView *r = [[MGMenuRowView alloc] initWithFrame:NSMakeRect(12, y, W - 24, 30)];
            r.title = modes[i]; r.enabled = (i != 7); r.showCheck = YES; r.checked = (i == 0);
            if (i == 1) [r setHoveredForTest:YES];
            [root addSubview:r]; y += 30;
        }
        [root addSubview:[[MGMenuSeparatorView alloc] initWithFrame:NSMakeRect(12, y, W - 24, 13)]]; y += 13;
        l = [[MGMenuSectionLabel alloc] initWithFrame:NSMakeRect(12, y, W - 24, sec)];
        l.text = @"副读数"; [root addSubview:l]; y += sec;
        for (NSString *t in @[@"无", @"CPU 温度", @"电池温度"]) {
            MGMenuRowView *r = [[MGMenuRowView alloc] initWithFrame:NSMakeRect(12, y, W - 24, 30)];
            r.title = t; r.enabled = YES; r.showCheck = YES; r.checked = [t isEqualToString:@"电池温度"];
            [root addSubview:r]; y += 30;
        }
    }

    [root layoutSubtreeIfNeeded];
    NSBitmapImageRep *rep = [root bitmapImageRepForCachingDisplayInRect:root.bounds];
    [root cacheDisplayInRect:root.bounds toBitmapImageRep:rep];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    BOOL ok = [png writeToFile:[NSString stringWithUTF8String:path] atomically:YES];
    printf("menu render: %s (%s)\n", path, ok ? "ok" : "fail");
    return ok ? 0 : 1;
}
