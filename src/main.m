//
//  main.m
//  MonitorGent
//

#import <Cocoa/Cocoa.h>
#import "MGAppDelegate.h"
#import "MGSampler.h"
#import "MGSelfTest.h"
#import "MGStatusIcon.h"
#import "MGMenuPanel.h"
#import "MGToast.h"
#include <string.h>

static MGAppDelegate *gDelegate = nil;

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplication *app = [NSApplication sharedApplication];
        [app setActivationPolicy:NSApplicationActivationPolicyAccessory];

        gDelegate = [[MGAppDelegate alloc] init];
        app.delegate = gDelegate;

        // 冒烟自检：不启动 UI，直接把一帧数据打到标准输出，便于命令行验证
        for (int i = 1; i < argc; i++) {
            if (strcmp(argv[i], "--selftest") == 0) return MGMainSelfTest();
            if (strcmp(argv[i], "--battery-probe") == 0) { MGPrintBatteryProbe(); return 0; }
            if (strcmp(argv[i], "--hover-selftest") == 0) return MGMainHoverTest();
            if (strcmp(argv[i], "--history-selftest") == 0) return MGMainHistorySelfTest();
            if (strcmp(argv[i], "--history-dump") == 0) return MGMainHistoryDump();
            if (strcmp(argv[i], "--update-check") == 0) return MGUpdateCheckCLI();
            if (strcmp(argv[i], "--bt-probe") == 0) return MGBluetoothProbeCLI();
            if (strcmp(argv[i], "--render-power-toast") == 0 && i + 1 < argc) {
                BOOL dark = !(i + 2 < argc && strcmp(argv[i + 2], "light") == 0);
                NSImage *img = [MGToast renderWithTitle:@"检测到反向供电" badge:@"已记录"
                                               rightText:@"查看电路 ›" headline:nil
                                                  detail:@"USB-C @2 处于 Source 角色并检测到外部连接，请检查外设与线缆"
                                                footnote:@"已立即写入历史库 · 告警记录 · 菜单栏亮红点"
                                                    hint:@"点一下打开电路页 · 12 秒后自动收起"
                                                   width:324 height:116 tone:MGToastToneDanger dark:dark];
                NSData *tiff = [img TIFFRepresentation];
                NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff];
                NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                BOOL ok = [png writeToFile:[NSString stringWithUTF8String:argv[i + 1]] atomically:YES];
                printf("反向供电弹窗已渲染: %s (%s)\n", argv[i + 1], ok ? "ok" : "fail");
                return ok ? 0 : 1;
            }
            if (strcmp(argv[i], "--render-battery-toast") == 0 && i + 1 < argc) {
                BOOL dark = !(i + 2 < argc && strcmp(argv[i + 2], "light") == 0);
                NSImage *img = [MGToast renderWithTitle:@"蓝牙设备电量低" badge:nil
                                               rightText:@"15%" headline:@"QingLong 4.0 Ultra 8K"
                                                  detail:@"电量仅剩 15%，请及时充电"
                                                footnote:nil hint:@"点一下打开 I/O 页 · 10 秒后自动收起"
                                                   width:300 height:92 tone:MGToastToneWarning dark:dark];
                NSData *tiff = [img TIFFRepresentation];
                NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff];
                NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                BOOL ok = [png writeToFile:[NSString stringWithUTF8String:argv[i + 1]] atomically:YES];
                printf("低电量弹窗已渲染: %s (%s)\n", argv[i + 1], ok ? "ok" : "fail");
                return ok ? 0 : 1;
            }
            if (strcmp(argv[i], "--fan-probe") == 0) {
                return MGFanProbeCLI((i + 1 < argc) ? atoi(argv[i + 1]) : 10);
            }
            if (strcmp(argv[i], "--fan-report") == 0) {
                return MGFanReportCLI((i + 1 < argc && argv[i + 1][0] != '-') ? argv[i + 1] : NULL);
            }
            if ((strcmp(argv[i], "--export") == 0 || strcmp(argv[i], "--export-json") == 0)
                && i + 1 < argc) {
                return MGMainHistoryExport(argv[i + 1], strcmp(argv[i], "--export-json") == 0);
            }
            if ((strcmp(argv[i], "--render-toast") == 0 ||
                 strcmp(argv[i], "--render-toast-light") == 0) && i + 1 < argc) {
                return MGRenderToastToPNG(argv[i + 1], strcmp(argv[i], "--render-toast") == 0);
            }
            if ((strcmp(argv[i], "--render-fixture") == 0 ||
                 strcmp(argv[i], "--render-fixture-light") == 0) && i + 1 < argc) {
                BOOL dark = (strcmp(argv[i], "--render-fixture") == 0);
                NSInteger page = 0;
                if (i + 2 < argc) page = atoi(argv[i + 2]);
                return MGRenderFixtureToPNG(argv[i + 1], dark, page);
            }
            if ((strcmp(argv[i], "--render-panel") == 0 ||
                 strcmp(argv[i], "--render-panel-light") == 0) && i + 1 < argc) {
                BOOL dark = (strcmp(argv[i], "--render-panel") == 0);
                NSInteger page = 0;
                if (i + 2 < argc) page = atoi(argv[i + 2]);
                return MGRenderPanelToPNG(argv[i + 1], dark, page);
            }
            if (strcmp(argv[i], "--watch") == 0) {
                int secs = (i + 1 < argc) ? atoi(argv[i + 1]) : 12;
                return MGMainWatch(secs);
            }
            if (strcmp(argv[i], "--render-temps") == 0 && i + 1 < argc) {
                return MGRenderTempIconsToPNG(argv[i + 1]);
            }
            if (strcmp(argv[i], "--render-icons") == 0 && i + 1 < argc) {
                MGGaugeStyle sheetStyle = MGGaugeStylePill;
                if (i + 2 < argc && strcmp(argv[i + 2], "ring") == 0) sheetStyle = MGGaugeStyleRing;
                NSImage *sheet = MGPressureIconSheetStyle(110, sheetStyle);
                NSData *tiff = [sheet TIFFRepresentation];
                NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff];
                NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                BOOL ok = [png writeToFile:[NSString stringWithUTF8String:argv[i + 1]] atomically:YES];
                printf("图标对照图: %s (%s)\n", argv[i + 1], ok ? "ok" : "fail");
                return ok ? 0 : 1;
            }
            if (strcmp(argv[i], "--render-menu") == 0 && i + 1 < argc) {
                int kind = (i + 2 < argc) ? atoi(argv[i + 2]) : 0;
                return MGRenderMenuMockToPNG(argv[i + 1], kind);
            }
            if (strcmp(argv[i], "--render-status-extras") == 0 && i + 1 < argc) {
                // 多选副读数对照表：主读数 + 1~4 项附加（温度计/纯文字混排）
                NSArray<NSArray *> *rows = @[
                    @[@"37%", @[@{@"kind":@1, @"text":@"25.2°C", @"temp":@25.2, @"battery":@YES}]],
                    @[@"69%", @[@{@"kind":@1, @"text":@"42.3°C", @"temp":@42.3, @"battery":@NO},
                                @{@"kind":@0, @"text":@"18.4W"}]],
                    @[@"54%", @[@{@"kind":@1, @"text":@"25.2°C", @"temp":@25.2, @"battery":@YES},
                                @{@"kind":@0, @"text":@"18.4W"},
                                @{@"kind":@0, @"text":@"1.2k"},
                                @{@"kind":@0, @"text":@"1.42"}]],
                    @[@"54%", @[@{@"kind":@0, @"text":@"69%"},
                                @{@"kind":@0, @"text":@"↓1.2M"}]],
                    @[@"", @[@{@"kind":@1, @"text":@"25.2°C", @"temp":@25.2, @"battery":@NO}]],
                ];
                NSUInteger n = rows.count;
                CGFloat scale = 2.0, iconSize = 18, cellW = 320, cellH = 30;
                NSImage *canvas = [[NSImage alloc] initWithSize:NSMakeSize(cellW * 2, cellH * n)];
                [canvas lockFocus];
                for (NSUInteger r = 0; r < n; r++) {
                    for (int d = 0; d < 2; d++) {
                        BOOL dark = d == 0;
                        CGFloat x0 = d * cellW, y0 = (n - 1 - r) * cellH;
                        [[NSColor colorWithSRGBRed:(dark?0.11:0.93) green:(dark?0.11:0.93)
                                             blue:(dark?0.12:0.94) alpha:1] setFill];
                        NSRectFill(NSMakeRect(x0, y0, cellW, cellH));
                        NSImage *ic = MGStatusCompositeImageMulti(0.54, 2, rows[r][0], rows[r][1],
                                                                  iconSize, scale, dark, 0, MGGaugeStylePill);
                        [ic drawInRect:NSMakeRect(x0 + 14, y0 + (cellH - iconSize) / 2, ic.size.width, iconSize)];
                    }
                }
                [canvas unlockFocus];
                NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:[canvas TIFFRepresentation]];
                NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                BOOL ok = [png writeToFile:[NSString stringWithUTF8String:argv[i + 1]] atomically:YES];
                printf("副读数对照图: %s (%s)\n", argv[i + 1], ok ? "ok" : "fail");
                return ok ? 0 : 1;
            }
            if (strcmp(argv[i], "--render-status") == 0 && i + 1 < argc) {
                // 模拟菜单栏组合：压力胶囊 压力数 ｜ 温度计 温度数（深/浅两行）
                CGFloat scale = 2.0, iconSize = 18;
                MGGaugeStyle gaugeStyle = MGGaugeStylePill;
                if (i + 2 < argc && strcmp(argv[i + 2], "ring") == 0) gaugeStyle = MGGaugeStyleRing;
                NSString *pct = @"54%", *temp = @"25.9°C";
                // 四行：深/浅 × 常态/降频红点，一眼对照红点有没有糊住数字
                NSImage *rows[4];
                rows[0] = MGStatusCompositeImage(0.54, 2, pct, YES, 25.9, YES, temp,
                                                 iconSize, scale, YES, 0, gaugeStyle);
                rows[1] = MGStatusCompositeImage(0.54, 2, pct, YES, 25.9, YES, temp,
                                                 iconSize, scale, YES, 1, gaugeStyle);
                rows[2] = MGStatusCompositeImage(0.54, 2, pct, YES, 25.9, YES, temp,
                                                 iconSize, scale, NO, 0, gaugeStyle);
                rows[3] = MGStatusCompositeImage(0.54, 2, pct, YES, 25.9, YES, temp,
                                                 iconSize, scale, NO, 1, gaugeStyle);
                CGFloat W = 0;
                for (int i = 0; i < 4; i++) W = MAX(W, rows[i].size.width);
                W += 32;
                CGFloat rowH = 34;
                NSImage *canvas = [[NSImage alloc] initWithSize:NSMakeSize(W, rowH * 4)];
                [canvas lockFocus];
                for (int r = 0; r < 4; r++) {
                    CGFloat y0 = (3 - r) * rowH;   // 第0行在最上（深色常态）
                    BOOL dark = (r < 2);
                    NSImage *icon = rows[r];
                    [[NSColor colorWithSRGBRed:(dark?0.11:0.93) green:(dark?0.11:0.93)
                                         blue:(dark?0.12:0.94) alpha:1] setFill];
                    NSRectFill(NSMakeRect(0, y0, W, rowH));
                    [icon drawInRect:NSMakeRect(16, y0 + (rowH - iconSize)/2,
                                                icon.size.width, iconSize)];
                }
                [canvas unlockFocus];
                NSData *tiff = [canvas TIFFRepresentation];
                NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:tiff];
                NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
                BOOL ok = [png writeToFile:[NSString stringWithUTF8String:argv[i + 1]] atomically:YES];
                printf("菜单栏组合图: %s (%s)\n", argv[i + 1], ok ? "ok" : "fail");
                return ok ? 0 : 1;
            }
        }

        [app run];
    }
    return 0;
}
