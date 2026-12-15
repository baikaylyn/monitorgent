// dumpframe.m —— 从视频里抽一帧 PNG，用来自检画面
// 编译: clang -fobjc-arc -framework Foundation -framework AppKit -framework AVFoundation -o dumpframe dumpframe.m
// 用法: ./dumpframe <video> <seconds> <out.png>
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 4) { fprintf(stderr, "usage: dumpframe <video> <sec> <out.png>\n"); return 2; }
        AVAsset *asset = [AVAsset assetWithURL:[NSURL fileURLWithPath:@(argv[1])]];
        AVAssetImageGenerator *gen = [AVAssetImageGenerator assetImageGeneratorWithAsset:asset];
        gen.appliesPreferredTrackTransform = YES;
        gen.requestedTimeToleranceBefore = kCMTimeZero;
        gen.requestedTimeToleranceAfter = kCMTimeZero;
        NSError *err = nil;
        CGImageRef img = [gen copyCGImageAtTime:CMTimeMakeWithSeconds(atof(argv[2]), 600) actualTime:NULL error:&err];
        if (!img) { fprintf(stderr, "grab: %s\n", err.localizedDescription.UTF8String); return 1; }
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:img];
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        [png writeToFile:@(argv[3]) atomically:YES];
        printf("dumped %s (%zux%zu)\n", argv[3], CGImageGetWidth(img), CGImageGetHeight(img));
    }
    return 0;
}
