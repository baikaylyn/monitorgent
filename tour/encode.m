// encode.m —— 把 JPEG 帧序列编码成 H.264 MP4（AVFoundation，无第三方依赖）
// 编译: clang -fobjc-arc -O2 -framework Foundation -framework AppKit -framework AVFoundation \
//          -framework CoreMedia -framework CoreVideo -o encode encode.m
// 用法: ./encode <framesDir> <fps> <out.mp4> [w] [h] [bitrate]
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <AVFoundation/AVFoundation.h>
#import <CoreVideo/CoreVideo.h>

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 4) {
            fprintf(stderr, "usage: encode <framesDir> <fps> <out.mp4> [w] [h] [bitrate]\n");
            return 2;
        }
        NSString *dir = @(argv[1]);
        int fps = atoi(argv[2]);
        NSString *outPath = @(argv[3]);
        int W = argc > 4 ? atoi(argv[4]) : 1920;
        int H = argc > 5 ? atoi(argv[5]) : 1080;
        int bitrate = argc > 6 ? atoi(argv[6]) : 16000000;
        if (fps <= 0) fps = 60;

        NSArray *all = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL];
        NSMutableArray *names = [NSMutableArray array];
        for (NSString *n in all) {
            if ([n hasSuffix:@".jpg"] || [n hasSuffix:@".png"]) [names addObject:n];
        }
        [names sortUsingSelector:@selector(compare:)];
        if (names.count == 0) { fprintf(stderr, "no frames in %s\n", argv[1]); return 1; }
        printf("frames: %lu  %dx%d @%dfps\n", (unsigned long)names.count, W, H, fps);

        [[NSFileManager defaultManager] removeItemAtPath:outPath error:NULL];
        NSError *err = nil;
        AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:[NSURL fileURLWithPath:outPath]
                                                         fileType:AVFileTypeMPEG4 error:&err];
        if (!writer) { fprintf(stderr, "writer: %s\n", err.localizedDescription.UTF8String); return 1; }

        NSDictionary *settings = @{
            AVVideoCodecKey: AVVideoCodecTypeH264,
            AVVideoWidthKey: @(W),
            AVVideoHeightKey: @(H),
            AVVideoCompressionPropertiesKey: @{
                AVVideoAverageBitRateKey: @(bitrate),
                AVVideoMaxKeyFrameIntervalKey: @(fps * 2),
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoAllowFrameReorderingKey: @YES,
            },
        };
        AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo
                                                                      outputSettings:settings];
        input.expectsMediaDataInRealTime = NO;
        AVAssetWriterInputPixelBufferAdaptor *adaptor =
            [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input
                                                          sourcePixelBufferAttributes:@{
                (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA),
                (id)kCVPixelBufferWidthKey: @(W),
                (id)kCVPixelBufferHeightKey: @(H),
            }];
        if (![writer canAddInput:input]) { fprintf(stderr, "canAddInput failed\n"); return 1; }
        [writer addInput:input];
        if (![writer startWriting]) { fprintf(stderr, "startWriting: %s\n", writer.error.localizedDescription.UTF8String); return 1; }
        [writer startSessionAtSourceTime:kCMTimeZero];

        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        __block int idx = 0;
        __block BOOL failed = NO;

        for (NSString *n in names) {
            @autoreleasepool {
                NSImage *img = [[NSImage alloc] initWithContentsOfFile:[dir stringByAppendingPathComponent:n]];
                CGImageRef cg = [img CGImageForProposedRect:NULL context:NULL hints:NULL];
                if (!cg) continue;
                while (!input.isReadyForMoreMediaData) usleep(1000);
                CVPixelBufferRef pb = NULL;
                CVPixelBufferPoolCreatePixelBuffer(NULL, adaptor.pixelBufferPool, &pb);
                if (!pb) { failed = YES; break; }
                CVPixelBufferLockBaseAddress(pb, 0);
                void *base = CVPixelBufferGetBaseAddress(pb);
                size_t bpr = CVPixelBufferGetBytesPerRow(pb);
                CGContextRef ctx = CGBitmapContextCreate(base, W, H, 8, bpr, cs,
                                    kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
                if (ctx) {
                    CGContextSetRGBFillColor(ctx, 0, 0, 0, 1);
                    CGContextFillRect(ctx, CGRectMake(0, 0, W, H));
                    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
                    // CGBitmapContext 的原点在左下，直接绘制即得到视频所需的行序
                    CGContextDrawImage(ctx, CGRectMake(0, 0, W, H), cg);
                    CGContextRelease(ctx);
                }
                CVPixelBufferUnlockBaseAddress(pb, 0);
                BOOL ok = [adaptor appendPixelBuffer:pb withPresentationTime:CMTimeMake(idx, fps)];
                CVPixelBufferRelease(pb);
                if (!ok) { failed = YES; break; }
                idx++;
                if (idx % 300 == 0) printf("  %d/%lu\n", idx, (unsigned long)names.count);
            }
        }
        if (failed) fprintf(stderr, "append failed: %s\n", writer.error.localizedDescription.UTF8String);
        [input markAsFinished];
        dispatch_semaphore_t sem = dispatch_semaphore_create(0);
        [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(sem); }];
        dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
        CGColorSpaceRelease(cs);
        if (writer.status != AVAssetWriterStatusCompleted) {
            fprintf(stderr, "FAILED: %s\n", writer.error.localizedDescription.UTF8String);
            return 1;
        }
        NSDictionary *attr = [[NSFileManager defaultManager] attributesOfItemAtPath:outPath error:NULL];
        double mb = [attr[NSFileSize] doubleValue] / 1048576.0;
        printf("OK -> %s  %.1f MB  %d frames\n", outPath.UTF8String, mb, idx);
    }
    return 0;
}
