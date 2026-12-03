//
//  MGStatusIcon.h
//  MonitorGent
//
//  菜单栏图标的绘制：一个竖排胶囊液柱，液柱高度 = 压力百分比，颜色 = 压力等级
//  （绿 正常 / 黄 偏紧 / 红 危急），与「活动监视器」的内存压力配色一致。
//
//  图标必须是彩色（isTemplate = NO），否则会被菜单栏统一染成单色。
//

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

/// 压力等级配色：1/0 绿、2 黄、4 红（兼容更高的等级值）
NSColor *MGPressureRingColor(int level);

/// 生成菜单栏图标（胶囊液柱）。fraction 0…1，pointSize 通常 16，scale 取屏幕的 backingScaleFactor
/// dark=YES 用白色描边（深色菜单栏），NO 用深灰描边（浅色菜单栏）
NSImage *MGPressureRingImage(double fraction, int level, CGFloat pointSize, CGFloat scale,
                            BOOL dark);

/// 把三档颜色与液柱高度拼成一张对照图（自检用）
NSImage *MGPressureIconSheet(CGFloat cellSize);

#pragma mark - 温度计（菜单栏副读数）

/// 温度分色：battery=YES 用电池阈值（蓝/绿/橙/红），否则用 SoC 阈值
NSColor *MGTempBandColor(double celsius, BOOL battery);

/// 带颜色的温度计图标：空心轮廓 + 分色液柱，贴近 macOS 菜单栏参考图
/// celsius 为 NAN 时画灰色空管；pointSize 为高度，scale 为屏幕 backing scale
/// dark=YES 用白色轮廓（深色菜单栏），NO 用深灰轮廓（浅色菜单栏）
NSImage *MGThermometerImage(double celsius, BOOL battery, CGFloat pointSize,
                            CGFloat scale, BOOL dark);

/// 菜单栏合成图：压力胶囊 压力数 ｜ 温度计 温度数（文字一并画进位图，精确控制排布）
/// ringText / tempText 传 nil 或空串则不占位；alert=YES 在胶囊右上角点一个红点（正在降频）
NSImage *MGStatusCompositeImage(double ringFrac, int pressureLevel, NSString * _Nullable ringText,
                                BOOL showThermometer, double tempC, BOOL batteryTemp,
                                NSString * _Nullable tempText,
                                CGFloat ringSize, CGFloat scale, BOOL dark,
                                BOOL alert);

/// 温度计低/中/高对照图（自检用）
NSImage *MGTempIconSheet(CGFloat cellH);

NS_ASSUME_NONNULL_END
