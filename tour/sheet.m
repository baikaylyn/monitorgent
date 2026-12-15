// sheet.m —— 从视频里等间隔抽 16 帧拼成 4×4 联系表，用于整体画面检查
// 编译: clang -fobjc-arc -O2 -framework Foundation -framework AppKit -framework AVFoundation -framework CoreMedia -o sheet sheet.m
// 用法: ./sheet <video> <out.png> [count]
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 3) { fprintf(stderr, "usage: sheet <video> <out.png> [count]\n"); return 2; }
        int cols = 4, rows = 4, count = argc > 3 ? atoi(argv[3]) : 16;
        AVAsset *asset = [AVAsset assetWithURL:[NSURL fileURLWithPath:@(argv[1])]];
        double dur = CMTimeGetSeconds(asset.duration);
        AVAssetImageGenerator *gen = [AVAssetImageGenerator assetImageGeneratorWithAsset:asset];
        gen.appliesPreferredTrackTransform = YES;
        gen.requestedTimeToleranceBefore = kCMTimeZero;
        gen.requestedTimeToleranceAfter = kCMTimeZero;
        gen.maximumSize = CGSizeMake(480, 270);

        CGFloat tw = 480, th = 270, pad = 6;
        CGFloat W = cols * (tw + pad) + pad, H = rows * (th + pad) + pad;
        NSBitmapImageRep *canvas = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
            pixelsWide:W pixelsHigh:H bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
            colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:canvas];
        [NSGraphicsContext saveGraphicsState];
        [NSGraphicsContext setCurrentContext:ctx];
        [[NSColor colorWithWhite:0.06 alpha:1] setFill];
        NSRectFill(NSMakeRect(0, 0, W, H));

        for (int i = 0; i < count && i < cols * rows; i++) {
            double t = dur * (i + 0.5) / count;
            CGImageRef img = [gen copyCGImageAtTime:CMTimeMakeWithSeconds(t, 600) actualTime:NULL error:NULL];
            if (!img) continue;
            int cx = i % cols, cy = i / cols;
            NSRect r = NSMakeRect(pad + cx * (tw + pad), H - (pad + (cy + 1) * (th + pad)), tw, th);
            NSImage *ns = [[NSImage alloc] initWithCGImage:img size:NSMakeSize(tw, th)];
            [ns drawInRect:r fromRect:NSZeroRect operation:NSCompositeSourceOver fraction:1.0];
            NSString *lab = [NSString stringWithFormat:@"%.1fs", t];
            [lab drawAtPoint:NSMakePoint(r.origin.x + 6, r.origin.y + 4)
              withAttributes:@{NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium],
                               NSForegroundColorAttributeName: [NSColor colorWithWhite:1 alpha:0.75]}];
            CGImageRelease(img);
        }
        [NSGraphicsContext restoreGraphicsState];
        NSData *png = [canvas representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        [png writeToFile:@(argv[2]) atomically:YES];
        printf("sheet -> %s  (%dx%d, %d frames from %.1fs)\n", argv[2], (int)W, (int)H, count, dur);
    }
    return 0;
}
