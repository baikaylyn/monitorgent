#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""给 MonitorGent 源码快照打「高倍率离屏渲染」补丁。

只用于生成导览片素材，**不改仓库**：
  1. MG_RENDER_SCALE=<n>   面板/弹窗按 n 倍像素渲染（默认 1，走原有 1x 路径）
  2. MG_DUMP_CARDS=<json>  导出当前页每张卡片的矩形（面板坐标，pt）
  3. MG_RENDER_RANGE=<0|1|2> / MG_RENDER_COMPARE=<0|1>  历史页三档与「对比上周」开关
  4. --render-status-one <png> <scale> <dark> <badge> <ring>  单条菜单栏状态项

用法：python3 patch_renderer.py <快照里的 src 目录>
"""
import sys, os

src = sys.argv[1]
p = os.path.join(src, 'MGSelfTest.m')
s = open(p, encoding='utf-8').read()

anchor = 'static int MGRenderPanelCommon(MGSnapshot *snap,'
cls = '''// ---- 导览片素材补丁：高倍率离屏用的宿主视图 ----
@interface MGBackdropHost : NSView
@property (nonatomic, strong) NSColor *backdropColor;
@end
@implementation MGBackdropHost
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    if (self.backdropColor) { [self.backdropColor setFill]; NSRectFill(self.bounds); }
}
@end

'''
assert anchor in s, 'MGSelfTest.m 锚点 1'
s = s.replace(anchor, cls + anchor, 1)

old = """        NSImage *canvas = [[NSImage alloc] initWithSize:size];
        [panel.appearance performAsCurrentDrawingAppearance:^{
            [canvas lockFocusFlipped:YES];
            [backdrop setFill];
            NSRectFill(NSMakeRect(0, 0, size.width, size.height));
            [panel drawRect:panel.bounds];
            [canvas unlockFocus];
        }];

        NSBitmapImageRep *rep = nil;
        for (NSImageRep *r in canvas.representations) {
            if ([r isKindOfClass:NSBitmapImageRep.class]) { rep = (NSBitmapImageRep *)r; break; }
        }
        if (!rep) {
            NSData *tiff = [canvas TIFFRepresentation];
            rep = [NSBitmapImageRep imageRepWithData:tiff];
        }
        if (!rep) return 2;
"""
new = """        // ---- 导览片素材补丁：MG_RENDER_SCALE 倍率 + MG_DUMP_CARDS 导出卡片矩形 ----
        CGFloat rs = 1.0;
        const char *rsEnv = getenv("MG_RENDER_SCALE");
        if (rsEnv && atof(rsEnv) > 0) rs = atof(rsEnv);

        NSBitmapImageRep *rep = nil;
        if (rs > 1.0) {
            NSInteger pw = (NSInteger)ceil(size.width * rs);
            NSInteger ph = (NSInteger)ceil(size.height * rs);
            MGBackdropHost *host = [[MGBackdropHost alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
            host.backdropColor = backdrop;
            panel.frame = NSMakeRect(0, 0, size.width, size.height);
            [host addSubview:panel];
            NSWindow *win = [[NSWindow alloc] initWithContentRect:host.bounds
                                                        styleMask:NSWindowStyleMaskBorderless
                                                          backing:NSBackingStoreBuffered defer:NO];
            win.appearance = panel.appearance;
            win.contentView = host;
            [win setFrameOrigin:NSMakePoint(-20000, -20000)];
            [win orderFront:nil];
            rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                        pixelsWide:pw pixelsHigh:ph
                                                     bitsPerSample:8 samplesPerPixel:4
                                                            hasAlpha:YES isPlanar:NO
                                                      colorSpaceName:NSCalibratedRGBColorSpace
                                                         bytesPerRow:0 bitsPerPixel:0];
            rep.size = size;
            [host cacheDisplayInRect:host.bounds toBitmapImageRep:rep];
            [win orderOut:nil];
        } else {
            NSImage *canvas = [[NSImage alloc] initWithSize:size];
            [panel.appearance performAsCurrentDrawingAppearance:^{
                [canvas lockFocusFlipped:YES];
                [backdrop setFill];
                NSRectFill(NSMakeRect(0, 0, size.width, size.height));
                [panel drawRect:panel.bounds];
                [canvas unlockFocus];
            }];
            for (NSImageRep *r in canvas.representations) {
                if ([r isKindOfClass:NSBitmapImageRep.class]) { rep = (NSBitmapImageRep *)r; break; }
            }
            if (!rep) {
                NSData *tiff = [canvas TIFFRepresentation];
                rep = [NSBitmapImageRep imageRepWithData:tiff];
            }
        }
        if (!rep) return 2;

        const char *dumpPath = getenv("MG_DUMP_CARDS");
        if (dumpPath) {
            NSDictionary *cards = [panel valueForKey:@"cardRects"];
            NSMutableString *js = [NSMutableString string];
            [js appendFormat:@"{\\"page\\":%ld,\\"w\\":%.2f,\\"h\\":%.2f,\\"scale\\":%.2f,\\"cards\\":{",
                            (long)page, size.width, size.height, rs];
            BOOL first = YES;
            for (NSString *k in cards) {
                NSRect r = [cards[k] rectValue];
                if (!first) [js appendString:@","];
                first = NO;
                [js appendFormat:@"\\"%@\\":[%.2f,%.2f,%.2f,%.2f]", k,
                                r.origin.x, r.origin.y, r.size.width, r.size.height];
            }
            [js appendString:@"}}"];
            [js writeToFile:[NSString stringWithUTF8String:dumpPath] atomically:YES
                    encoding:NSUTF8StringEncoding error:nil];
        }
"""
assert old in s, 'MGSelfTest.m 锚点 2'
s = s.replace(old, new, 1)

old2 = """            panel.historyPreviousSeries = MGFixturePreviousSeries();
            [panel setCompareEnabledForFixture:YES];"""
new2 = """            panel.historyPreviousSeries = MGFixturePreviousSeries();
            [panel setCompareEnabledForFixture:YES];
            // ---- 导览片素材补丁：MG_RENDER_RANGE / MG_RENDER_COMPARE ----
            const char *rgEnv = getenv("MG_RENDER_RANGE");
            if (rgEnv) {
                MGHistoryRange rg = (MGHistoryRange)atoi(rgEnv);
                panel.historyRange = rg;
                panel.historySeries = MGFixtureHistorySeries(rg);
            }
            const char *cmpEnv = getenv("MG_RENDER_COMPARE");
            if (cmpEnv) [panel setCompareEnabledForFixture:atoi(cmpEnv) ? YES : NO];"""
assert old2 in s, 'MGSelfTest.m 锚点 3'
s = s.replace(old2, new2, 1)
open(p, 'w', encoding='utf-8').write(s)

# ---- main.m：单条菜单栏状态项 ----
pm = os.path.join(src, 'main.m')
m = open(pm, encoding='utf-8').read()
anchor_m = '            if (strcmp(argv[i], "--render-status") == 0 && i + 1 < argc) {'
add_m = '''            if (strcmp(argv[i], "--render-status-one") == 0 && i + 5 < argc) {
                // 导览片素材补丁：<png> <scale> <dark 0/1> <badge 0/1/2> <ring 0/1>
                CGFloat sc = atof(argv[i + 2]);
                BOOL dk = atoi(argv[i + 3]) != 0;
                int badge = atoi(argv[i + 4]);
                MGGaugeStyle gs = atoi(argv[i + 5]) ? MGGaugeStyleRing : MGGaugeStylePill;
                NSImage *img = MGStatusCompositeImage(0.54, 2, @"54%", YES, 25.9, YES, @"25.9°C",
                                                     18, sc, dk, badge, gs);
                NSBitmapImageRep *rp = nil;
                for (NSImageRep *r in img.representations) {
                    if ([r isKindOfClass:NSBitmapImageRep.class]) { rp = (NSBitmapImageRep *)r; break; }
                }
                NSData *png = [rp representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                BOOL ok = [png writeToFile:[NSString stringWithUTF8String:argv[i + 1]] atomically:YES];
                printf("菜单栏单项: %s (%s) %ldx%ld\\n", argv[i + 1], ok ? "ok" : "fail",
                       (long)rp.pixelsWide, (long)rp.pixelsHigh);
                return ok ? 0 : 1;
            }
'''
assert anchor_m in m, 'main.m 锚点'
open(pm, 'w', encoding='utf-8').write(m.replace(anchor_m, add_m + anchor_m, 1))

# ---- MGAnomalyToast.m：弹窗倍率 ----
pt = os.path.join(src, 'MGAnomalyToast.m')
t = open(pt, encoding='utf-8').read()
old_t = """    NSImage *canvas = [[NSImage alloc] initWithSize:NSInsetRect(NSMakeRect(0, 0, size.width, size.height), -12, -12).size];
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
    return canvas;"""
new_t = """    NSImage *canvas = [[NSImage alloc] initWithSize:NSInsetRect(NSMakeRect(0, 0, size.width, size.height), -12, -12).size];
    NSSize big = canvas.size;
    view.frame = NSMakeRect(12, 12, size.width, size.height);
    NSColor *back = dark ? [NSColor colorWithSRGBRed:0.16 green:0.16 blue:0.18 alpha:1.0]
                         : [NSColor colorWithSRGBRed:0.86 green:0.86 blue:0.88 alpha:1.0];
    // ---- 导览片素材补丁：MG_RENDER_SCALE 倍率 ----
    CGFloat rs = 1.0;
    const char *rsEnv = getenv("MG_RENDER_SCALE");
    if (rsEnv && atof(rsEnv) > 0) rs = atof(rsEnv);
    if (rs > 1.0) {
        MGToastHost *host = [[MGToastHost alloc] initWithFrame:NSMakeRect(0, 0, big.width, big.height)];
        host.backdropColor = back;
        [host addSubview:view];
        NSWindow *win = [[NSWindow alloc] initWithContentRect:host.bounds
                                                    styleMask:NSWindowStyleMaskBorderless
                                                      backing:NSBackingStoreBuffered defer:NO];
        win.appearance = view.appearance;
        win.contentView = host;
        [win setFrameOrigin:NSMakePoint(-20000, -20000)];
        [win orderFront:nil];
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                                       pixelsWide:(NSInteger)ceil(big.width * rs)
                                                                       pixelsHigh:(NSInteger)ceil(big.height * rs)
                                                                    bitsPerSample:8 samplesPerPixel:4
                                                                           hasAlpha:YES isPlanar:NO
                                                                     colorSpaceName:NSCalibratedRGBColorSpace
                                                                        bytesPerRow:0 bitsPerPixel:0];
        rep.size = big;
        [host cacheDisplayInRect:host.bounds toBitmapImageRep:rep];
        [win orderOut:nil];
        NSImage *out = [[NSImage alloc] initWithSize:big];
        [out addRepresentation:rep];
        return out;
    }
    [view.appearance performAsCurrentDrawingAppearance:^{
        [canvas lockFocusFlipped:YES];
        [back setFill];
        NSRectFill(NSMakeRect(0, 0, big.width, big.height));
        [view drawRect:view.bounds];
        [canvas unlockFocus];
    }];
    return canvas;"""
assert old_t in t, 'MGAnomalyToast.m 锚点'
t = t.replace(old_t, new_t, 1)
cls_t = '''
// ---- 导览片素材补丁：高倍率弹窗宿主视图 ----
@interface MGToastHost : NSView
@property (nonatomic, strong) NSColor *backdropColor;
@end
@implementation MGToastHost
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    if (self.backdropColor) { [self.backdropColor setFill]; NSRectFill(self.bounds); }
}
@end

'''
anchor_t = '@implementation MGAnomalyToast'
assert anchor_t in t, 'MGAnomalyToast.m 类锚点'
t = t.replace(anchor_t, cls_t + anchor_t, 1)
open(pt, 'w', encoding='utf-8').write(t)

print('补丁已应用：', src)
