//
//  MGDraw.h
//  MonitorGent
//
//  绘制原语与数值格式化。除液态玻璃外均无状态。
//  从 MGPanelView.m 抽出（期 2 slice 2A/2B），行为不变。
//

#import <Cocoa/Cocoa.h>
#import "MGTypes.h"
#import "MGTheme.h"

NS_ASSUME_NONNULL_BEGIN

void MGDrawLiquidGlass(NSRect b, NSPoint spec, BOOL hasMouse, CGFloat pulse, BOOL dark);
NSString *MGPressureText(int level);
void MGDrawText(NSString *text, NSRect rect, CGFloat size, NSColor *color,
                       NSFontWeight weight, NSTextAlignment align, BOOL mono);
CGFloat MGTextWidth(NSString *text, CGFloat size, NSFontWeight weight, BOOL mono);
void MGDrawCard(NSRect rect);
void MGDrawBar(NSRect rect, double fraction, NSColor *color);
/// 小号强调胶囊（角色 / 连接状态 / 记录标签）
void MGDrawPill(NSString *text, CGFloat x, CGFloat y, NSColor *tint);
void MGDrawRingDot(NSPoint center, CGFloat radius, CGFloat width, NSColor *color);
void MGDrawDot(NSPoint center, CGFloat radius, NSColor *color);
void MGTempAutoRange(double gMin, double gMax, BOOL hasSample, double *lo, double *hi);
void MGDrawRangeBar(NSRect rect, double minV, double maxV, double avgV,
                           double lo, double hi, NSColor *color);
void MGDrawRing(NSRect rect, double fraction, NSColor *color,
                       NSString *value, NSString *caption);
void MGDrawSegmentedRing(NSRect rect, const double *fractions, NSColor *_Nonnull const *_Nonnull colors,
                                int count, NSString *value, NSString *caption);
void MGDrawSparklineScaled(NSArray<NSNumber *> *values, NSRect rect, NSColor *color,
                                  double fixedMax);
void MGDrawSparkline(NSArray<NSNumber *> *values, NSRect rect, NSColor *color);

/// 历史曲线（「历史」页专用）：
/// 与上面的迷你趋势图不同——x 轴按整段时间固定等分、不随相位滚动，
/// NAN 处断线（不压缩 x 轴），适合回看 1 小时 / 24 小时 / 7 天。
/// previous 非 nil 时再叠一条虚线（同一坐标范围），用于「本周 vs 上周」对比
void MGDrawHistoryCurve(NSArray<NSNumber *> *values, NSArray<NSNumber *> * _Nullable previous,
                        NSRect rect, NSColor *color, double fixedMax);

/// 曲线 hover 探针：按与曲线完全相同的坐标规则，在某一点画竖线 + 圆点。
/// 返回该点的纵坐标（画不成就返回 NAN），调用方按需用它避让标签。
double MGDrawCurveProbe(NSArray<NSNumber *> *values, NSArray<NSNumber *> * _Nullable previous,
                        NSRect rect, NSUInteger index, double fixedMax, NSColor *color);
void MGDrawCountryBadge(NSString *code, NSPoint p);
NSString *MGWatts(double w);
NSString *MGTemp(double t);
void MGDrawFlowRibbon(CGFloat x0, CGFloat yA0, CGFloat yA1,
                             CGFloat x1, CGFloat yB0, CGFloat yB1, NSColor *color);
void MGDrawPowerFlow(NSRect box, double inputW, double sysW,
                            double cpuW, double gpuW, double aneW, double dramW,
                            double battW, BOOL onAC);
NSString *MGGB(uint64_t bytes);
NSString *MGBytesShort(double b);
NSString *MGUptime(double seconds);
NSString *MGPowerStateText(MGSnapshot *s);
NSString *MGRate(double bps);

NS_ASSUME_NONNULL_END
