//
//  MGLowBatteryToast.m
//  MonitorGent
//

#import "MGLowBatteryToast.h"
#import "MGDraw.h"
#import "MGTheme.h"

const CGFloat kMGBattToastWidth = 300;
const CGFloat kMGBattToastDuration = 10;

static NSString *MGBattTruncate(NSString *text, CGFloat size, NSFontWeight weight, CGFloat maxW) {
    if (!text.length) return @"";
    if (MGTextWidth(text, size, weight, NO) <= maxW) return text;
    NSMutableString *s = [text mutableCopy];
    while (s.length > 1 &&
           MGTextWidth([s stringByAppendingString:@"…"], size, weight, NO) > maxW) {
        [s deleteCharactersInRange:NSMakeRange(s.length - 1, 1)];
    }
    return [s stringByAppendingString:@"…"];
}

@interface MGLowBatteryToastView : NSView
@property (nonatomic, copy) NSString *deviceName;
@property (nonatomic, copy) NSString *detail;
@property (nonatomic) int pct;
@property (nonatomic, copy, nullable) void (^onOpen)(void);
@end

@implementation MGLowBatteryToastView

- (BOOL)isFlipped { return YES; }

- (void)drawRect:(NSRect)dirtyRect {
    CGFloat w = NSWidth(self.bounds);
    NSColor *accent = self.pct <= 10 ? MGAccentDanger() : MGAccentWarm();

    NSRect card = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:card xRadius:12 yRadius:12];
    [[NSColor controlBackgroundColor] setFill];
    [bg fill];
    [[accent colorWithAlphaComponent:0.45] setStroke];
    bg.lineWidth = 1;
    [bg stroke];

    CGFloat x0 = 14, innerW = w - x0 - 14, y = 12;

    // 头行：电量图标点 + 标题，右侧百分比
    MGDrawDot(NSMakePoint(x0 + 3.5, y + 7), 3.5, accent);
    MGDrawText(@"蓝牙设备电量低", NSMakeRect(x0 + 14, y, innerW - 74, 14), 11,
               [NSColor labelColor], NSFontWeightSemibold, NSTextAlignmentLeft, NO);
    NSString *pctText = [NSString stringWithFormat:@"%d%%", self.pct];
    MGDrawText(pctText, NSMakeRect(x0 + innerW - 62, y, 62, 14), 10, accent,
               NSFontWeightSemibold, NSTextAlignmentRight, YES);
    y += 20;

    // 设备名
    NSString *name = self.deviceName.length ? self.deviceName : @"蓝牙设备";
    MGDrawText(MGBattTruncate(name, 11, NSFontWeightMedium, innerW),
               NSMakeRect(x0, y, innerW, 15), 11, [NSColor labelColor],
               NSFontWeightMedium, NSTextAlignmentLeft, NO);
    y += 19;

    // 提示：请及时充电
    NSString *detail = self.detail.length ? self.detail : @"电量偏低，请及时充电";
    MGDrawText(MGBattTruncate(detail, 9.5, NSFontWeightRegular, innerW),
               NSMakeRect(x0, y, innerW, 13), 9.5, [NSColor secondaryLabelColor],
               NSFontWeightRegular, NSTextAlignmentLeft, NO);
    y += 17;

    MGDrawText(@"点一下打开 I/O 页 · 10 秒后自动收起",
               NSMakeRect(x0, y, innerW, 12), 8.5, [NSColor tertiaryLabelColor],
               NSFontWeightRegular, NSTextAlignmentLeft, NO);
}

- (void)mouseDown:(NSEvent *)event {
    if (self.onOpen) self.onOpen();
}

@end

@implementation MGLowBatteryToast {
    NSPanel *_panel;
    MGLowBatteryToastView *_view;
    NSTimer *_timer;
}

- (void)showWithDeviceName:(NSString *)deviceName
                    detail:(NSString *)detail
                       pct:(int)pct
                anchorView:(NSView *)anchor
                    onOpen:(void (^)(void))onOpen {
    [self dismiss];

    NSSize size = NSMakeSize(kMGBattToastWidth, 92);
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
        _view = [[MGLowBatteryToastView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
        _view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        _panel.contentView = _view;
    }
    _view.frame = NSMakeRect(0, 0, size.width, size.height);
    _view.deviceName = deviceName;
    _view.detail = detail;
    _view.pct = pct;

    __weak typeof(self) weakSelf = self;
    _view.onOpen = ^{
        __strong typeof(weakSelf) self2 = weakSelf;
        [self2 dismiss];
        if (onOpen) onOpen();
    };

    // 贴着菜单栏图标下方：右边缘对齐图标右边缘，再夹进屏幕可见区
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

    _timer = [NSTimer scheduledTimerWithTimeInterval:kMGBattToastDuration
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

+ (NSImage *)renderImageWithDeviceName:(NSString *)deviceName
                                detail:(NSString *)detail
                                   pct:(int)pct
                                  dark:(BOOL)dark {
    NSSize size = NSMakeSize(kMGBattToastWidth, 92);
    MGLowBatteryToastView *view = [[MGLowBatteryToastView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    view.deviceName = deviceName;
    view.detail = detail;
    view.pct = pct;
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