//
//  MGTheme.h
//  MonitorGent
//
//  布局常量、动效时钟、配色与字体：无状态，随时可单测。
//  从 MGPanelView.m 抽出（期 2 slice 2A/2B），只为可维护性，行为不变。
//

#import <Cocoa/Cocoa.h>

NS_ASSUME_NONNULL_BEGIN

extern const CGFloat kMGWidth;
extern const CGFloat kMGPad;
extern const CGFloat kMGCardPad;
extern const CGFloat kMGRadius;
extern const CGFloat kMGGap;
extern const CGFloat kMGTabH;

extern CGFloat gMGRingSweep;
extern CGFloat gMGPulse;
extern CGFloat gMGScrollPhase;

NSColor *MGRGB(double r, double g, double b);
NSColor *MGAdaptive(double darkWhite, double darkAlpha,
                           double lightWhite, double lightAlpha);
NSColor *MGAdaptiveRGB(double dr, double dg, double db,
                              double lr, double lg, double lb);
NSColor *MGAccentPower(void);
NSColor *MGAccentMem(void);
NSColor *MGAccentSystem(void);
NSColor *MGAccentBatt(void);
NSColor *MGAccentWarm(void);
NSColor *MGAccentDanger(void);
NSColor *MGAccentViolet(void);
NSColor *MGAccentSystemTint(void);
NSColor *MGMemApp(void);
NSColor *MGMemWired(void);
NSColor *MGMemComp(void);
NSColor *MGMemAvail(void);
NSColor *MGTempColor(double t);
NSColor *MGPressureColor(int level);
NSColor *MGPressureTextColor(int level);
NSFont *MGFont(CGFloat size, NSFontWeight weight, BOOL mono);
NSGradient *MGGradient(NSColor *color, NSArray<NSColor *> *stops, int kind);

// 高频缓存色（dynamicProvider 每次新建对象会造成堆压力）
NSColor *MGCardFill(void);
NSColor *MGCardBorder(void);
NSColor *MGTrackFill(void);
NSColor *MGSecondary(void);
NSColor *MGTertiary(void);
NSColor *MGSelHover(void);
NSColor *MGDivider(void);

NS_ASSUME_NONNULL_END
