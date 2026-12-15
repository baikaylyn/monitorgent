//
//  MGUpdate.h
//  MonitorGent
//
//  版本更新检查：只认「版本号」，界面里不出现仓库地址、不出现 GitHub 字样。
//  走 GitHub Releases API 取最新 tag 与 DMG 资产，24 小时内不重复请求。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MGUpdateStatus) {
    MGUpdateStatusIdle = 0,
    MGUpdateStatusChecking,
    MGUpdateStatusUpToDate,
    MGUpdateStatusAvailable,
    MGUpdateStatusFailed,
};

@interface MGUpdate : NSObject

+ (instancetype)shared;

@property (nonatomic, readonly) MGUpdateStatus status;
@property (nonatomic, readonly, copy, nullable) NSString *latestVersion;
@property (nonatomic, readonly, copy, nullable) NSString *downloadURL;
@property (nonatomic, readonly, copy) NSString *currentVersion;

/// 面板按钮与副文案（都只谈版本，不谈来源）
@property (nonatomic, readonly, copy) NSString *buttonTitle;
@property (nonatomic, readonly, copy) NSString *detailText;
@property (nonatomic, readonly) BOOL hasNewVersion;

/// 状态变化回调（主线程）
@property (nonatomic, copy, nullable) void (^onChange)(void);

/// 启动时调用：24 小时内检查过就直接用缓存，不发请求
- (void)checkIfDue;

/// 用户点按钮时调用：无条件查一次
- (void)checkNow;

/// 有新版本时打开下载页（DMG 直链优先），没有就什么都不做
- (void)openDownloadPage;

+ (BOOL)isVersion:(NSString *)lhs newerThan:(NSString *)rhs;

/// 供自检使用：把 Releases 页面 JSON（旧路径）解析成 {version, downloadURL}
+ (nullable NSDictionary<NSString *, NSString *> *)parseReleaseData:(NSData *)data;

/// 从 /releases/tag/v0.19.0 这样的路径里取版本号
+ (nullable NSString *)versionFromReleasePath:(NSString *)path;

+ (BOOL)runSelfTest;

@end

NS_ASSUME_NONNULL_END