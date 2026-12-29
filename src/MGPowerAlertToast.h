//
//  MGPowerAlertToast.h
//  MonitorGent
//
//  反向供电「立即弹窗」：非激活卡片，贴着菜单栏图标下方滑出，
//  红色描边 +「已记录」标签，12 秒自动收起，点一下打开「电路」页。
//

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

extern const CGFloat kMGPowerToastWidth;
extern const CGFloat kMGPowerToastHeight;
extern const CGFloat kMGPowerToastDuration;

@interface MGPowerAlertToast : NSObject

- (void)showWithTitle:(NSString *)title
               detail:(NSString *)detail
             recorded:(BOOL)recorded
           anchorView:(nullable NSView *)anchor
               onOpen:(nullable void (^)(void))onOpen;

- (void)dismiss;

+ (NSImage *)renderImageWithTitle:(NSString *)title
                           detail:(NSString *)detail
                         recorded:(BOOL)recorded
                             dark:(BOOL)dark;

@end

NS_ASSUME_NONNULL_END