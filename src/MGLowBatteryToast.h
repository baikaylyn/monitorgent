//
//  MGLowBatteryToast.h
//  MonitorGent
//
//  蓝牙设备低电量「弹窗」提示：贴着菜单栏图标下方滑出的小卡片，
//  非激活面板（不抢焦点），10 秒自动收起，点一下打开面板的 I/O 页。
//

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

extern const CGFloat kMGBattToastWidth;
extern const CGFloat kMGBattToastDuration;

@interface MGLowBatteryToast : NSObject

- (void)showWithDeviceName:(NSString *)deviceName
                    detail:(NSString *)detail
                     pct:(int)pct
                anchorView:(nullable NSView *)anchor
                    onOpen:(nullable void (^)(void))onOpen;

- (void)dismiss;

/// 离屏出图（--render-battery-toast 用），与线上同一套绘制代码
+ (NSImage *)renderImageWithDeviceName:(NSString *)deviceName
                                detail:(NSString *)detail
                                   pct:(int)pct
                                  dark:(BOOL)dark;

@end

NS_ASSUME_NONNULL_END