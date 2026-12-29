//
//  MGToast.m
//  MonitorGent
//

#import "MGToast.h"
#import "MGDraw.h"
#import "MGTheme.h"

static NSString *MGToastTruncate(NSString *text, CGFloat size, NSFontWeight weight, CGFloat maxW) {
    if (!text.length) return @"";
    if (MGTextWidth(text, size, weight, NO) <= maxW) return text;
    NSMutableString *s = [text mutableCopy];
    while (s.length > 1 &&
           MGTextWidth([s stringByAppendingString:@"…"], size, weight, NO) > maxW) {
        [s deleteCharactersInRange:NSMakeRange(s.length - 1, 1)];
    }
    return [s stringByAppendingString:@"…"];
}

/// 按字符把正文折成最多两行，避免关键信息被截成省略号
static NSArray<NSString *> *MGToastWrap(NSString *text, CGFloat size, CGFloat maxW) {
    if (!text.length) return @[];
    if (MGTextWidth(text, size, NSFontWeightRegular, NO) <= maxW) return @[text];
    NSMutableString *first = [NSMutableString string];
    NSUInteger split = 0;
    for (NSUInteger i = 0; i < text.length; i++) {
        NSString *c = [text substringWithRange:NSMakeRange(i, 1)];
        if (MGTextWidth([first stringByAppendingString:c], size, NSFontWeightRegular, NO) > maxW) break;
        [first appendString:c];
        split = i + 1;
    }
    if (split == 0) return @[MGToastTruncate(text, size, NSFontWeightRegular, maxW)];
    NSString *rest = [text substringFromIndex:split];
    if (!rest.length) return @[first];
    return @[first, MGToastTruncate(rest, size, NSFontWeightRegular, maxW)];
}

static NSColor *MGToastAccent(MGToastTone tone) {
    switch (tone) {
        case MGToastToneDanger:  return MGAccentDanger();
        case MGToastToneWarning: return MGAccentWarm();
        case MGToastToneInfo:
        default:                 return MGAccentPower();
    }
}

@interface MGToastView : NSView
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy, nullable) NSString *badge;
@property (nonatomic, copy, nullable) NSString *rightText;
@property (nonatomic, copy, nullable) NSString *headline;
@property (nonatomic, copy, nullable) NSString *detail;
@property (nonatomic, copy, nullable) NSString *footnote;
@property (nonatomic, copy) NSString *hint;
@property (nonatomic) MGToastTone tone;
@property (nonatomic, copy, nullable) void (^onOpen)(void);
@end

@implementation MGToastView

- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    CGFloat w = NSWidth(self.bounds);
    CGFloat h = NSHeight(self.bounds);
    NSColor *accent = MGToastAccent(self.tone);

    NSRect card = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:card xRadius:12 yRadius:12];
    [[NSColor controlBackgroundColor] setFill];
    [bg fill];
    [[accent colorWithAlphaComponent:0.45] setStroke];
    bg.lineWidth = 1;
    [bg stroke];

    CGFloat x0 = 14, innerW = w - x0 - 14, y = 12;

    // 头行：色点 + 标题（+ 记录标签） + 右侧摘要 / 动作提示
    MGDrawDot(NSMakePoint(x0 + 3.5, y + 7), 3.5, accent);
    CGFloat rightW = 0;
    if (self.rightText.length) {
        rightW = MIN(96, ceil(MGTextWidth(self.rightText, 9.5, NSFontWeightSemibold, NO)) + 2);
        MGDrawText(self.rightText, NSMakeRect(x0 + innerW - rightW, y, rightW, 14), 9.5, accent,
                   NSFontWeightSemibold, NSTextAlignmentRight, NO);
    }
    CGFloat titleMaxW = innerW - 14 - (rightW > 0 ? rightW + 6 : 0);
    NSString *title = MGToastTruncate(self.title ?: @"", 11, NSFontWeightSemibold, titleMaxW);
    MGDrawText(title, NSMakeRect(x0 + 14, y, titleMaxW, 14), 11, [NSColor labelColor],
               NSFontWeightSemibold, NSTextAlignmentLeft, NO);
    if (self.badge.length) {
        CGFloat tw = MGTextWidth(title, 11, NSFontWeightSemibold, NO);
        CGFloat bw = MGTextWidth(self.badge, 8.5, NSFontWeightSemibold, NO) + 10;
        CGFloat bx = x0 + 14 + tw + 5;
        if (bx + bw <= x0 + innerW - rightW - 4) {
            NSRect tagR = NSMakeRect(bx, y + 1, bw, 14);
            NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:tagR xRadius:4 yRadius:4];
            [[accent colorWithAlphaComponent:0.14] setFill];
            [tp fill];
            [[accent colorWithAlphaComponent:0.30] setStroke];
            tp.lineWidth = 1;
            [tp stroke];
            MGDrawText(self.badge, NSMakeRect(bx + 5, y + 2.5, bw - 10, 11), 8.5, accent,
                       NSFontWeightSemibold, NSTextAlignmentCenter, NO);
        }
    }
    y += 20;

    if (self.headline.length) {
        MGDrawText(MGToastTruncate(self.headline, 11, NSFontWeightMedium, innerW),
                   NSMakeRect(x0, y, innerW, 15), 11, [NSColor labelColor],
                   NSFontWeightMedium, NSTextAlignmentLeft, NO);
        y += 19;
    }

    NSArray<NSString *> *lines = MGToastWrap(self.detail ?: @"", 9.5, innerW);
    for (NSUInteger i = 0; i < lines.count && i < 2; i++) {
        MGDrawText(lines[i], NSMakeRect(x0, y + i * 13, innerW, 13), 9.5,
                   [NSColor secondaryLabelColor], NSFontWeightRegular, NSTextAlignmentLeft, NO);
    }
    if (lines.count) y += lines.count >= 2 ? 29 : 16;

    if (self.footnote.length) {
        MGDrawText(MGToastTruncate(self.footnote, 8.5, NSFontWeightRegular, innerW),
                   NSMakeRect(x0, y, innerW, 12), 8.5, [NSColor secondaryLabelColor],
                   NSFontWeightRegular, NSTextAlignmentLeft, NO);
    }

    if (self.hint.length) {
        MGDrawText(MGToastTruncate(self.hint, 8.5, NSFontWeightRegular, innerW),
                   NSMakeRect(x0, h - 24, innerW, 12), 8.5, [NSColor tertiaryLabelColor],
                   NSFontWeightRegular, NSTextAlignmentLeft, NO);
    }
}

- (void)mouseDown:(NSEvent *)event {
    if (self.onOpen) self.onOpen();
}

@end

@implementation MGToast {
    NSPanel *_panel;
    MGToastView *_view;
    NSTimer *_timer;
}

- (void)showWithTitle:(NSString *)title
                badge:(NSString *)badge
            rightText:(NSString *)rightText
             headline:(NSString *)headline
               detail:(NSString *)detail
             footnote:(NSString *)footnote
                 hint:(NSString *)hint
                width:(CGFloat)width
               height:(CGFloat)height
             duration:(NSTimeInterval)duration
                 tone:(MGToastTone)tone
           anchorView:(NSView *)anchor
               onOpen:(void (^)(void))onOpen {
    [self dismiss];

    NSSize size = NSMakeSize(width, height);
    if (!_panel) {
        _panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, size.width, size.height)
                                            styleMask:(NSWindowStyleMaskBorderless |
                                                       NSWindowStyleMaskNonactivatingPanel)
                                              backing:NSBackingStoreBuffered
                                                defer:NO];
        _panel.opaque = NO;
        _panel.backgroundColor = [NSColor clearColor];
        _panel.hasShadow = YES;
        _panel.level = NSStatusWindowLevel;
        _panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces |
                                    NSWindowCollectionBehaviorFullScreenAuxiliary |
                                    NSWindowCollectionBehaviorTransient;
        _panel.movable = NO;
        _panel.ignoresMouseEvents = NO;
    }
    [_panel setFrame:NSMakeRect(0, 0, size.width, size.height) display:NO];

    if (!_view) {
        _view = [[MGToastView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
        _view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        _panel.contentView = _view;
    }
    _view.frame = NSMakeRect(0, 0, size.width, size.height);
    _view.title = title ?: @"";
    _view.badge = badge;
    _view.rightText = rightText;
    _view.headline = headline;
    _view.detail = detail;
    _view.footnote = footnote;
    _view.hint = hint ?: @"";
    _view.tone = tone;

    __weak typeof(self) weakSelf = self;
    _view.onOpen = ^{
        __strong typeof(weakSelf) self2 = weakSelf;
        [self2 dismiss];
        if (onOpen) onOpen();
    };

    // 贴着菜单栏图标下方：右边缘对齐图标右边缘，再夹进屏幕可见区
    NSRect target = NSMakeRect(0, 0, size.width, size.height);
    NSRect anchorScreenRect = NSZeroRect;
    if (anchor && anchor.window) {
        NSRect anchorScreen = [anchor.window convertRectToScreen:
                               [anchor convertRect:anchor.bounds toView:nil]];
        anchorScreenRect = anchorScreen;
        NSScreen *screen = anchor.window.screen ?: [NSScreen mainScreen];
        NSRect vis = screen.visibleFrame;
        CGFloat right = MIN(NSMaxX(anchorScreen) + 4, NSMaxX(vis) - 8);
        CGFloat x = right - size.width;
        if (x < NSMinX(vis) + 8) x = NSMinX(vis) + 8;
        CGFloat top = NSMinY(anchorScreen) - 6;
        CGFloat yPos = top - size.height;
        if (yPos + size.height > NSMaxY(vis)) yPos = NSMaxY(vis) - size.height;
        if (yPos < NSMinY(vis) + 8) yPos = NSMinY(vis) + 8;
        target.origin = NSMakePoint(x, yPos);
    } else if (NSScreen.mainScreen) {
        NSRect vis = NSScreen.mainScreen.visibleFrame;
        target.origin = NSMakePoint(NSMaxX(vis) - size.width - 12, NSMaxY(vis) - size.height - 8);
    }
    [_panel setFrame:target display:NO];

    if (getenv("MG_TOAST_DEBUG")) {
        NSString *dump = [NSString stringWithFormat:
            @"screen=%@\nvisible=%@\nanchorScreen=%@\ntarget=%@\n",
            NSStringFromRect((anchor.window.screen ?: NSScreen.mainScreen).frame),
            NSStringFromRect((anchor.window.screen ?: NSScreen.mainScreen).visibleFrame),
            NSStringFromRect(anchorScreenRect),
            NSStringFromRect(target)];
        [dump writeToFile:@"/tmp/mg-toast-geom.txt" atomically:YES
                 encoding:NSUTF8StringEncoding error:nil];
    }

    _panel.alphaValue = 0;
    [_panel orderFrontRegardless];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.16;
        _panel.animator.alphaValue = 1;
    } completionHandler:nil];

    _timer = [NSTimer scheduledTimerWithTimeInterval:MAX(0.5, duration)
                                              target:self
                                            selector:@selector(dismiss)
                                            userInfo:nil
                                             repeats:NO];
}

- (void)dismiss {
    [_timer invalidate];
    _timer = nil;
    if (!_panel.isVisible) return;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.14;
        _panel.animator.alphaValue = 0;
    } completionHandler:^{
        [self->_panel orderOut:nil];
    }];
}

+ (NSImage *)renderWithTitle:(NSString *)title
                       badge:(NSString *)badge
                   rightText:(NSString *)rightText
                    headline:(NSString *)headline
                      detail:(NSString *)detail
                    footnote:(NSString *)footnote
                        hint:(NSString *)hint
                       width:(CGFloat)width
                      height:(CGFloat)height
                        tone:(MGToastTone)tone
                        dark:(BOOL)dark {
    NSSize size = NSMakeSize(width, height);
    MGToastView *view = [[MGToastView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    view.title = title ?: @"";
    view.badge = badge;
    view.rightText = rightText;
    view.headline = headline;
    view.detail = detail;
    view.footnote = footnote;
    view.hint = hint ?: @"";
    view.tone = tone;
    view.appearance = [NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];

    NSImage *canvas = [[NSImage alloc] initWithSize:NSMakeSize(size.width + 24, size.height + 24)];
    NSSize big = canvas.size;
    view.frame = NSMakeRect(12, 12, size.width, size.height);
    [view.appearance performAsCurrentDrawingAppearance:^{
        [canvas lockFocusFlipped:YES];
        NSColor *back = dark ? [NSColor colorWithSRGBRed:0.16 green:0.16 blue:0.18 alpha:1.0]
                             : [NSColor colorWithSRGBRed:0.86 green:0.86 blue:0.88 alpha:1.0];
        [back setFill];
        NSRectFill(NSMakeRect(0, 0, big.width, big.height));
        [view drawRect:view.bounds];
        [canvas unlockFocus];
    }];
    return canvas;
}

+ (BOOL)runSelfTest {
    NSMutableString *log = [NSMutableString stringWithString:@"[统一弹窗]\n"];
    BOOL ok = YES;

    // 三种场景共用一套布局：后台异常（92）/ 低电量（92）/ 反向供电双行正文（116）
    NSArray *lines = MGToastWrap(@"USB-C @2 处于 Source 角色并检测到外部连接，请检查外设与线缆",
                                 9.5, 324 - 28);
    BOOL wrapOK = lines.count >= 1 && lines.count <= 2;
    for (NSString *line in lines) {
        if (MGTextWidth(line, 9.5, NSFontWeightRegular, NO) > 316 - 28 + 0.5) wrapOK = NO;
    }
    NSArray *longLines = MGToastWrap(@"这是一段故意写得很长很长的提示文字用来验证两行折行以后第二行会被安全截断而不是溢出弹窗边界",
                                     9.5, 324 - 28);
    if (longLines.count != 2) wrapOK = NO;
    if (!wrapOK) ok = NO;
    [log appendFormat:@"  %@ 正文折行 %lu 行（长文本 %lu 行）\n", wrapOK ? @"✓" : @"✗",
     (unsigned long)lines.count, (unsigned long)longLines.count];

    NSImage *img = [self renderWithTitle:@"检测到反向供电" badge:@"已记录" rightText:@"查看电路 ›"
                               headline:nil detail:@"USB-C @2 处于 Source 角色并检测到外部连接，请检查外设与线缆"
                               footnote:@"已立即写入历史库 · 告警记录 · 菜单栏亮红点"
                                   hint:@"点一下打开电路页 · 12 秒后自动收起"
                                  width:324 height:116 tone:MGToastToneDanger dark:YES];
    BOOL imgOK = img.size.width > 316 && img.size.height > 104;
    if (!imgOK) ok = NO;
    [log appendFormat:@"  %@ 离屏出图 %.0f × %.0f\n", imgOK ? @"✓" : @"✗", img.size.width, img.size.height];

    NSImage *small = [self renderWithTitle:@"后台异常耗电" badge:nil rightText:@"异常分 100"
                                 headline:@"MGHeatTest · 能耗 65.0× 自身基线"
                                   detail:@"不在前台、无可见窗口 · 已持续 1 分钟"
                                 footnote:nil hint:@"点一下看详情 · 10 秒后自动收起"
                                    width:300 height:92 tone:MGToastToneDanger dark:NO];
    BOOL smallOK = small.size.width > 300 && small.size.height > 92;
    if (!smallOK) ok = NO;
    [log appendFormat:@"  %@ 紧凑卡片 %.0f × %.0f\n", smallOK ? @"✓" : @"✗", small.size.width, small.size.height];

    printf("%s", log.UTF8String);
    printf("%s\n", ok ? "[统一弹窗] 自检通过" : "[统一弹窗] 自检失败");
    return ok;
}

@end