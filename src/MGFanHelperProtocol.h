//
//  MGFanHelperProtocol.h
//  MonitorGent
//
//  App ↔ 特权组件（root LaunchDaemon）之间的 XPC 协议。
//  组件只做三件事：报状态、按风扇序号写目标转速、交还系统自动。
//  所有写入都在组件内按 F{i}Mn–F{i}Mx 再钳一次，App 传错也写不坏。
//

#import <Foundation/Foundation.h>

#define kMGFanHelperLabel   @"com.wilkins.monitorgent.fanhelper"
#define kMGFanHelperMach    @"com.wilkins.monitorgent.fanhelper"

NS_ASSUME_NONNULL_BEGIN

@protocol MGFanHelperProtocol <NSObject>

/// 返回组件协议版本（1）与 SMC 读到的风扇数量
- (void)pingWithReply:(void (^)(int version, int fanCount))reply;

/// 接管第 index 台风扇并写入目标转速（RPM）。成功时 F{index}Md 已被置 1。
- (void)setFan:(int)index rpm:(double)rpm reply:(void (^)(BOOL ok, NSString *message))reply;

/// 交还第 index 台风扇给系统（F{index}Md = 0）
- (void)setAuto:(int)index reply:(void (^)(BOOL ok, NSString *message))reply;

/// 交还全部风扇（App 退出 / 睡眠 / 出错时的兜底）
- (void)setAllAutoWithReply:(void (^)(BOOL ok, NSString *message))reply;

@end

NS_ASSUME_NONNULL_END