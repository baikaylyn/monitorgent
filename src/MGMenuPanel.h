//
//  MGMenuPanel.h
//  MonitorGent
//
//  自绘右键面板（参考 ClearGent 的深色卡片风格）：
//  原生 NSMenu 永远是毛玻璃材质，圆角、悬停、强调色都改不了；
//  这里换成无边框 NSPanel + 自绘圆角卡片，样式控制权全部收回。
//

#import <Cocoa/Cocoa.h>

/// 调试用离屏渲染：0 = 主面板，1 = 「菜单栏显示」子面板
int MGRenderMenuMockToPNG(const char *path, int kind);

/// 无边框面板：默认不能成为 key window，重写后 Esc / 点外部收起才能工作
@interface MGMenuPanel : NSPanel
@end

/// 面板底：上浅下深的实心深色卡片 + 1px 白色描边，圆角 13
@interface MGMenuCardView : NSView
@end

/// 一行菜单项：图标 + 标题 + 右侧补充信息 / 勾选 / 子菜单箭头
@interface MGMenuRowView : NSView
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *symbol;
@property (nonatomic, copy, nullable) NSColor *symbolColor;   // 可选：给图标单独上色（颜色预设用）
@property (nonatomic, copy) NSString *detail;
@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) BOOL destructive;   // 退出这种：悬停时走橙红
@property (nonatomic, assign) BOOL hasSubmenu;    // 右侧显示 chevron
@property (nonatomic, assign) BOOL showCheck;     // 右侧显示勾选位
@property (nonatomic, assign) BOOL checked;
@property (nonatomic, assign) BOOL active;        // 对应子面板正展开：常亮
@property (nonatomic, assign) BOOL accentDot;      // 右侧橙色圆点：有新版本可用
@property (nonatomic, assign) NSInteger detailTone;    // detail 配色：0 灰 / 1 绿(成功) / 2 橙(有更新) / 3 红(失败)
@property (nonatomic, copy) void (^onActivate)(void);
/// 测试用：强制悬停态
- (void)setHoveredForTest:(BOOL)hovered;
@end

/// 分隔线
@interface MGMenuSeparatorView : NSView
@end

/// 分组小标题（flyout 里用），或面板底部的版本号
@interface MGMenuSectionLabel : NSView
@property (nonatomic, copy) NSString *text;
@property (nonatomic, assign) BOOL centered;
@end

/// 顶部状态行：一颗会发光的圆点 + 主读数 + 副标题（告警原因）
@interface MGMenuHeaderView : NSView
@property (nonatomic, copy) NSString *text;
@property (nonatomic, copy) NSString *subtitle;
@property (nonatomic, assign) NSInteger tone;   // 0 正常青绿 / 1 黄 / 2 红
@end