//
//  MGPowerAlertToast.m
//  MonitorGent
//

#import "MGPowerAlertToast.h"
#import "MGDraw.h"
#import "MGTheme.h"

const CGFloat kMGPowerToastWidth = 316;
const CGFloat kMGPowerToastHeight = 116;
const CGFloat kMGPowerToastDuration = 12;

static NSString *MGPowerTruncate(NSString *text, CGFloat size, NSFontWeight weight, CGFloat maxW) {
    if (!text.length) return @"";
    if (MGTextWidth(text, size, weight, NO) <= maxW) return text;
    NSMutableString *s = [text mutableCopy];
    while (s.length > 1 &&
           MGTextWidth([s stringByAppendingString:@"…"], size, weight, NO) > maxW) {
        [s deleteCharactersInRange:NSMakeRange(s.length - 1, 1)];
    }
    return [s stringByAppendingString:@"…"];
}

@interface MGPowerAlertToastView : NSView
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *detail;
@property (nonatomic) BOOL recorded;
@property (nonatomic, copy, nullable) void (^onOpen)(void);
@end

@implementation MGPowerAlertToastView

- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    CGFloat w = NSWidth(self.bounds);
    NSColor *accent = MGAccentDanger();

    NSRect card = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:card xRadius:13 yRadius:13];
    [[NSColor controlBackgroundColor] setFill];
    [bg fill];
    [[accent colorWithAlphaComponent:0.48] setStroke];
    bg.lineWidth = 1;
    [bg stroke];

    CGFloat x0 = 14, innerW = w - x0 - 14, y = 12;

    // 头行：警示圆点 + 标题 +「已记录」标签 / 右侧跳转提示
    NSRect dotRect = NSMakeRect(x0, y + 2, 18, 18);
    [[accent colorWithAlphaComponent:0.16] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:dotRect] fill];
    MGDrawDot(NSMakePoint(NSMidX(dotRect), NSMidY(dotRect)), 3.2, accent);

    NSString *title = self.title.length ? self.title : @"检测到反向供电";
    MGDrawText(title, NSMakeRect(x0 + 25, y + 2, innerW - 25 - 46, 15), 11.5,
               [NSColor labelColor], NSFontWeightSemibold, NSTextAlignmentLeft, NO);
    if (self.recorded) {
        CGFloat tw = MGTextWidth(@"已记录", 8.5, NSFontWeightSemibold, NO) + 10;
        CGFloat titleW = MIN(MGTextWidth(title, 11.5, NSFontWeightSemibold, NO), innerW - 25 - 46);
        NSRect tagR = NSMakeRect(x0 + 25 + titleW + 6, y + 3, tw, 14);
        NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:tagR xRadius:4 yRadius:4];
        [[accent colorWithAlphaComponent:0.14] setFill];
        [tp fill];
        [[accent colorWithAlphaComponent:0.30] setStroke];
        tp.lineWidth = 1;
        [tp stroke];
        MGDrawText(@"已记录", NSMakeRect(tagR.origin.x + 5, tagR.origin.y + 1.5, tw - 10, 11),
                   8.5, accent, NSFontWeightSemibold, NSTextAlignmentCenter, NO);
    }
    MGDrawText(@"查看电路 ›", NSMakeRect(x0 + innerW - 52, y + 3, 52, 14), 9.0, accent,
               NSFontWeightSemibold, NSTextAlignmentRight, NO);
    y += 26;

    // 正文
    NSString *detail = self.detail.length ? self.detail : @"端口处于 Source 角色并检测到外部连接，请检查外接设备与线缆。";
    // 正文最多两行：按字符拆到两行，避免关键信息被截成省略号
    NSString *line1 = detail, *line2 = @"";
    if (MGTextWidth(detail, 9.5, NSFontWeightRegular, NO) > innerW) {
        NSMutableString *first = [NSMutableString string];
        NSUInteger split = 0;
        for (NSUInteger i = 0; i < detail.length; i++) {
            NSString *cand = [first stringByAppendingString:[detail substringWithRange:NSMakeRange(i, 1)]];
            if (MGTextWidth(cand, 9.5, NSFontWeightRegular, NO) > innerW) break;
            [first appendString:[detail substringWithRange:NSMakeRange(i, 1)]];
            split = i + 1;
        }
        line1 = [first copy];
        line2 = [detail substringFromIndex:split];
    }
    MGDrawText(line1, NSMakeRect(x0, y, innerW, 13), 9.5, [NSColor labelColor],
               NSFontWeightRegular, NSTextAlignmentLeft, NO);
    if (line2.length) {
        MGDrawText(MGPowerTruncate(line2, 9.5, NSFontWeightRegular, innerW),
                   NSMakeRect(x0, y + 13, innerW, 13), 9.5, [NSColor labelColor],
                   NSFontWeightRegular, NSTextAlignmentLeft, NO);
    }
    y += line2.length ? 30 : 18;

    // 记录说明
    NSString *foot = self.recorded
        ? @"已立即写入历史库 · 告警记录 · 菜单栏亮红点"
        : @"菜单栏亮红点 · 面板顶部显示告警条";
    MGDrawText(foot, NSMakeRect(x0, y, innerW, 13), 8.5, [NSColor secondaryLabelColor],
               NSFontWeightRegular, NSTextAlignmentLeft, NO);
    y += 17;
    MGDrawText(@"点一下打开电路页 · 12 秒后自动收起",
               NSMakeRect(x0, y, innerW, 12), 8.5, [NSColor tertiaryLabelColor],
               NSFontWeightRegular, NSTextAlignmentLeft, NO);
}

- (void)mouseDown:(NSEvent *)event {
    if (self.onOpen) self.onOpen();
}

@end

@implementation MGPowerAlertToast {
    NSPanel *_panel;
    MGPowerAlertToastView *_view;
    NSTimer *_timer;
}

- (void)showWithTitle:(NSString *)title
               detail:(NSString *)detail
             recorded:(BOOL)recorded
           anchorView:(NSView *)anchor
               onOpen:(void (^)(void))onOpen {
    [self dismiss];

    NSSize size = NSMakeSize(kMGPowerToastWidth, kMGPowerToastHeight);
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
        _view = [[MGPowerAlertToastView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
        _view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        _panel.contentView = _view;
    }
    _view.frame = NSMakeRect(0, 0, size.width, size.height);
    _view.title = title;
    _view.detail = detail;
    _view.recorded = recorded;

    __weak typeof(self) weakSelf = self;
    _view.onOpen = ^{
        __strong typeof(weakSelf) self2 = weakSelf;
        [self2 dismiss];
        if (onOpen) onOpen();
    };

    NSRect target = NSMakeRect(0, 0, size.width, size.height);
    if (anchor && anchor.window) {
        NSRect anchorScreen = [anchor.window convertRectToScreen:
                               [anchor convertRect:anchor.bounds toView:nil]];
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

    _panel.alphaValue = 0;
    [_panel orderFrontRegardless];
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *ctx) {
        ctx.duration = 0.16;
        _panel.animator.alphaValue = 1;
    } completionHandler:nil];

    _timer = [NSTimer scheduledTimerWithTimeInterval:kMGPowerToastDuration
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

+ (NSImage *)renderImageWithTitle:(NSString *)title
                           detail:(NSString *)detail
                         recorded:(BOOL)recorded
                             dark:(BOOL)dark {
    NSSize size = NSMakeSize(kMGPowerToastWidth, kMGPowerToastHeight);
    MGPowerAlertToastView *view = [[MGPowerAlertToastView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    view.title = title;
    view.detail = detail;
    view.recorded = recorded;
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

@end