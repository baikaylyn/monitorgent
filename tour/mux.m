// mux.m —— 把视频与配乐合并（AVFoundation，视频走 passthrough 不二次压缩）
// 编译: clang -fobjc-arc -O2 -framework Foundation -framework AVFoundation -framework CoreMedia -o mux mux.m
// 用法: ./mux <video.mp4> <audio.wav> <out.mp4>
#import <Foundation/Foundation.h>
#import <AVFoundation/AVFoundation.h>

static BOOL runExport(AVAssetExportSession *ex, NSString *out) {
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    [ex exportAsynchronouslyWithCompletionHandler:^{ dispatch_semaphore_signal(sem); }];
    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
    if (ex.status == AVAssetExportSessionStatusCompleted) return YES;
    fprintf(stderr, "export failed: %s\n", ex.error.localizedDescription.UTF8String);
    return NO;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 4) { fprintf(stderr, "usage: mux <video> <audio.wav> <out.mp4>\n"); return 2; }
        NSString *vPath = @(argv[1]), *aPath = @(argv[2]), *oPath = @(argv[3]);
        [[NSFileManager defaultManager] removeItemAtPath:oPath error:NULL];

        // 1) WAV -> AAC(m4a)，便于 passthrough 复用
        // 临时 m4a 带 pid：并行出片时多个 mux 不再互抢同一个 mg_score.m4a
        // （旧版固定文件名会让第二个进程报 "export failed: Cannot create file"）
        NSString *m4a = [NSTemporaryDirectory() stringByAppendingPathComponent:
            [NSString stringWithFormat:@"mg_score_%d.m4a",
             (int)[[NSProcessInfo processInfo] processIdentifier]]];
        [[NSFileManager defaultManager] removeItemAtPath:m4a error:NULL];
        AVURLAsset *aAsset = [AVURLAsset assetWithURL:[NSURL fileURLWithPath:aPath]];
        AVAssetExportSession *aEx = [AVAssetExportSession exportSessionWithAsset:aAsset
                                                                      presetName:AVAssetExportPresetAppleM4A];
        aEx.outputURL = [NSURL fileURLWithPath:m4a];
        aEx.outputFileType = AVFileTypeAppleM4A;
        if (!runExport(aEx, m4a)) return 1;

        // 2) 组合
        AVURLAsset *vAsset = [AVURLAsset assetWithURL:[NSURL fileURLWithPath:vPath]];
        AVURLAsset *a2 = [AVURLAsset assetWithURL:[NSURL fileURLWithPath:m4a]];
        AVMutableComposition *comp = [AVMutableComposition composition];
        NSError *err = nil;

        AVAssetTrack *vTrack = [[vAsset tracksWithMediaType:AVMediaTypeVideo] firstObject];
        AVAssetTrack *aTrack = [[a2 tracksWithMediaType:AVMediaTypeAudio] firstObject];
        if (!vTrack || !aTrack) { fprintf(stderr, "missing track\n"); return 1; }

        CMTime vDur = vAsset.duration;
        AVMutableCompositionTrack *cv = [comp addMutableTrackWithMediaType:AVMediaTypeVideo
                                                                 preferredTrackID:kCMPersistentTrackID_Invalid];
        [cv insertTimeRange:CMTimeRangeMake(kCMTimeZero, vDur) ofTrack:vTrack atTime:kCMTimeZero error:&err];
        cv.preferredTransform = vTrack.preferredTransform;

        CMTime aDur = CMTimeMinimum(a2.duration, vDur);
        AVMutableCompositionTrack *ca = [comp addMutableTrackWithMediaType:AVMediaTypeAudio
                                                                 preferredTrackID:kCMPersistentTrackID_Invalid];
        if (![ca insertTimeRange:CMTimeRangeMake(kCMTimeZero, aDur) ofTrack:aTrack atTime:kCMTimeZero error:&err]) {
            fprintf(stderr, "insert audio: %s\n", err.localizedDescription.UTF8String);
        }
        if (err) fprintf(stderr, "insert: %s\n", err.localizedDescription.UTF8String);

        AVAssetExportSession *ex = [AVAssetExportSession exportSessionWithAsset:comp
                                                                     presetName:AVAssetExportPresetPassthrough];
        ex.outputURL = [NSURL fileURLWithPath:oPath];
        ex.outputFileType = AVFileTypeMPEG4;
        ex.shouldOptimizeForNetworkUse = YES;
        if (!runExport(ex, oPath)) return 1;

        [[NSFileManager defaultManager] removeItemAtPath:m4a error:NULL];
        NSDictionary *attr = [[NSFileManager defaultManager] attributesOfItemAtPath:oPath error:NULL];
        printf("OK -> %s  %.1f MB  %.2fs\n", oPath.UTF8String,
               [attr[NSFileSize] doubleValue] / 1048576.0, CMTimeGetSeconds(vDur));
    }
    return 0;
}
