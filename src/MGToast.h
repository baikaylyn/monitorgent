//
//  MGToast.h
//  MonitorGent
//
//  菜单栏下方统一弹窗：非激活、不抢焦点，支持信息 / 提醒 / 危险三种色调，
//  供后台异常耗电、蓝牙低电量、反向供电三处共用。
//

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MGToastTone) {
    MGToastToneInfo = 0,
    MGToastToneWarning,
    MGToastToneDanger,
};

@interface MGToast : NSObject

- (void)showWithTitle:(NSString *)title
                badge:(nullable NSString *)badge
            rightText:(nullable NSString *)rightText
             headline:(nullable NSString *)headline
               detail:(nullable NSString *)detail
             footnote:(nullable NSString *)footnote
                 hint:(NSString *)hint
                width:(CGFloat)width
               height:(CGFloat)height
             duration:(NSTimeInterval)duration
                 tone:(MGToastTone)tone
           anchorView:(nullable NSView *)anchor
               onOpen:(nullable void (^)(void))onOpen;

- (void)dismiss;

/// 离屏出图（CLI 预览与自检用），与线上同一套绘制代码
+ (NSImage *)renderWithTitle:(NSString *)title
                       badge:(nullable NSString *)badge
                   rightText:(nullable NSString *)rightText
                    headline:(nullable NSString *)headline
                      detail:(nullable NSString *)detail
                    footnote:(nullable NSString *)footnote
                        hint:(NSString *)hint
                       width:(CGFloat)width
                      height:(CGFloat)height
                        tone:(MGToastTone)tone
                        dark:(BOOL)dark;

+ (BOOL)runSelfTest;

@end

NS_ASSUME_NONNULL_END