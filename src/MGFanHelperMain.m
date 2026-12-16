//
//  MGFanHelperMain.m
//  MonitorGent
//
//  特权风扇组件的入口（单独编译成 MGFanHelper，由 launchd 以 root 常驻）。
//  只暴露 MGFanHelperProtocol 里的三个写操作，任何写入都先按 SMC 的 F{i}Mn/Mx 钳制；
//  连接一断（App 退出 / 崩溃）立刻把全部风扇交还系统——这是最重要的兜底。
//

#import <Foundation/Foundation.h>
#import "MGFanHelperProtocol.h"
#import "MGSMC.h"
#include <math.h>

@interface MGFanHelper : NSObject <MGFanHelperProtocol, NSXPCListenerDelegate>
@property (nonatomic) int fanCount;
@end

@implementation MGFanHelper

- (instancetype)init {
    self = [super init];
    if (self) {
        _fanCount = 0;
        if (MGSMCOpen()) {
            double n = 0;
            if (MGSMCReadNamed("FNum", &n) && isfinite(n) && n > 0) {
                _fanCount = MIN((int)n, 4);
            }
        }
    }
    return self;
}

static BOOL mg_readFanRange(int index, double *mn, double *mx) {
    char kMn[8] = {0}, kMx[8] = {0};
    snprintf(kMn, sizeof(kMn), "F%dMn", index);
    snprintf(kMx, sizeof(kMx), "F%dMx", index);
    double a = NAN, b = NAN;
    if (!MGSMCReadNamed(kMn, &a) || !MGSMCReadNamed(kMx, &b)) return NO;
    if (!isfinite(a) || !isfinite(b) || b <= a) return NO;
    *mn = a; *mx = b;
    return YES;
}

- (BOOL)isValidIndex:(int)index {
    return index >= 0 && index < self.fanCount && index < 4;
}

- (void)pingWithReply:(void (^)(int, int))reply {
    reply(1, self.fanCount);
}

- (void)setFan:(int)index rpm:(double)rpm reply:(void (^)(BOOL, NSString *))reply {
    if (![self isValidIndex:index]) {
        reply(NO, @"风扇序号无效");
        return;
    }
    if (!isfinite(rpm)) {
        reply(NO, @"转速无效");
        return;
    }
    double mn = NAN, mx = NAN;
    if (!mg_readFanRange(index, &mn, &mx)) {
        reply(NO, [NSString stringWithFormat:@"读不到 F%dMn/F%dMx", index, index]);
        return;
    }
    // 组件侧再钳一次：App 发错也写不出去物理范围
    double clamped = MAX(mn, MIN(mx, rpm));
    char kMd[8] = {0}, kTg[8] = {0};
    snprintf(kMd, sizeof(kMd), "F%dMd", index);
    snprintf(kTg, sizeof(kTg), "F%dTg", index);

    // 先切到接管模式，再写目标转速；目标写失败就把模式退回去
    if (!MGSMCWriteU8Named(kMd, 1)) {
        reply(NO, [NSString stringWithFormat:@"写 %s 失败", kMd]);
        return;
    }
    if (!MGSMCWriteFloatNamed(kTg, (float)clamped)) {
        MGSMCWriteU8Named(kMd, 0);
        reply(NO, [NSString stringWithFormat:@"写 %s 失败", kTg]);
        return;
    }
    reply(YES, [NSString stringWithFormat:@"F%dTg = %.0f RPM", index, clamped]);
}

- (void)setAuto:(int)index reply:(void (^)(BOOL, NSString *))reply {
    if (![self isValidIndex:index]) {
        reply(NO, @"风扇序号无效");
        return;
    }
    char kMd[8] = {0};
    snprintf(kMd, sizeof(kMd), "F%dMd", index);
    if (!MGSMCWriteU8Named(kMd, 0)) {
        reply(NO, [NSString stringWithFormat:@"写 %s 失败", kMd]);
        return;
    }
    reply(YES, [NSString stringWithFormat:@"F%dMd = 0（系统自动）", index]);
}

- (void)setAllAutoWithReply:(void (^)(BOOL, NSString *))reply {
    BOOL allOK = YES;
    NSMutableString *msg = [NSMutableString string];
    for (int i = 0; i < self.fanCount && i < 4; i++) {
        char kMd[8] = {0};
        snprintf(kMd, sizeof(kMd), "F%dMd", i);
        BOOL ok = MGSMCWriteU8Named(kMd, 0);
        if (!ok) allOK = NO;
        [msg appendFormat:@"%@F%dMd→0", i ? @" " : @"", i];
    }
    reply(allOK, msg.length ? msg : @"没有风扇");
}

#pragma mark - NSXPCListenerDelegate

- (BOOL)listener:(NSXPCListener *)listener shouldAcceptNewConnection:(NSXPCConnection *)connection {
    connection.exportedInterface = [NSXPCInterface interfaceWithProtocol:@protocol(MGFanHelperProtocol)];
    connection.exportedObject = self;
    __weak typeof(self) weakSelf = self;
    connection.invalidationHandler = ^{
        // App 退出或崩溃：立刻把所有风扇交还系统，不让定速状态留在后台
        MGFanHelper *s = weakSelf;
        if (!s) return;
        [s setAllAutoWithReply:^(BOOL ok, NSString *message) {
            NSLog(@"[fan-helper] 连接断开，已交还系统：%@", message);
        }];
    };
    connection.interruptionHandler = ^{
        NSLog(@"[fan-helper] 连接中断");
    };
    [connection resume];
    return YES;
}

@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        MGFanHelper *delegate = [[MGFanHelper alloc] init];
        NSLog(@"[fan-helper] 启动，FNum = %d", delegate.fanCount);
        NSXPCListener *listener = [NSXPCListener serviceListener];
        listener.delegate = (id<NSXPCListenerDelegate>)delegate;
        [listener resume];
        [[NSRunLoop currentRunLoop] run];
    }
    return 0;
}