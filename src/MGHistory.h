//
//  MGHistory.h
//  MonitorGent
//
//  指标历史：1 分钟粒度落盘（SQLite），支持 1 小时 / 24 小时 / 7 天三档回看。
//  面板重启后数据还在，这是「昨天下午为什么烫 / 哪天掉电快」唯一能回答的地方。
//
//  线程模型：recordSnapshot 在主线程累加；写库与查询在私有串行队列，
//  结果回到主线程写缓存。绘制只读缓存，不碰数据库。
//

#import <Foundation/Foundation.h>
#import "MGTypes.h"
#import "MGRegistry.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MGHistoryRange) {
    MGHistoryRange1H = 0,
    MGHistoryRange24H,
    MGHistoryRange7D,
    MGHistoryRangeCount
};

NSTimeInterval MGHistoryRangeDuration(MGHistoryRange r);
/// 每根柱子覆盖的秒数（1h→1min，24h→5min，7d→30min）
NSTimeInterval MGHistoryRangeBucket(MGHistoryRange r);
NSInteger MGHistoryRangePoints(MGHistoryRange r);
NSString *MGHistoryRangeTitle(MGHistoryRange r);

@interface MGHistory : NSObject

+ (instancetype)shared;

/// 自检用：指定数据库路径，不写用户目录
- (instancetype)initWithDatabasePath:(NSString *)path NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, readonly, copy) NSString *databasePath;

/// 打开数据库并建表。重复调用安全。
- (BOOL)open;

/// 开始按 interval 累积，满 60 秒落一行（每指标取窗口均值）
- (void)startWithInterval:(NSTimeInterval)interval;

/// 每帧调用（主线程）。内部只做累加，落库异步。
- (void)recordSnapshot:(MGSnapshot *)s;

/// 立即把当前窗口写下去（退出前、自检用）
- (void)flush;

/// 缓存里的曲线，可能为空数组；调用前先 prefetchRange:
- (NSArray<NSNumber *> *)cachedSeriesForMetric:(MGMetric)m range:(MGHistoryRange)r;

/// 异步刷新某一档全部指标，完成后回调（主线程）
- (void)prefetchRange:(MGHistoryRange)r completion:(nullable void (^)(void))completion;

/// 由缓存曲线算出的 min / avg / max（字典键：min、avg、max、count）
- (NSDictionary<NSString *, NSNumber *> *)summaryForMetric:(MGMetric)m range:(MGHistoryRange)r;

/// 每天的电池健康 / 循环记录（长期趋势，保留 365 天）
- (void)recordDailyBatteryFromSnapshot:(MGSnapshot *)s;

- (void)clearAll;

/// 库里现有样本行数（面板页脚 / 自检）
- (NSInteger)sampleCount;

/// 一行文字摘要（命令行排查用）：样本数、最早/最新时间
- (NSString *)debugSummary;

/// 命令行自检：临时库 → 写入 → 查询 → 校验
+ (BOOL)runSelfTest;

@end

NS_ASSUME_NONNULL_END
