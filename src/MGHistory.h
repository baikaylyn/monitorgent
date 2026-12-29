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

/// 某档曲线的时间轴（unix 秒，等距、按桶对齐），点数与曲线一致。
/// 曲线取数与 hover 读数共用这一条规则，保证「第 i 个点」在任何地方都是同一个时刻。
NSArray<NSNumber *> *MGHistoryTimestampArray(time_t from, NSTimeInterval bucket, NSInteger points);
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

/// 反向供电等电源事件：立即同步写入 power_events 表（schema v2），返回是否成功。
/// 写入在历史库私有队列上同步执行（单行 INSERT，耗时 <1 ms），保证「检测到就先落盘」。
- (BOOL)recordPowerEventKind:(NSString *)kind signature:(NSString *)signature detail:(NSString *)detail;
/// 库中电源事件总数（自检 / 排查用）
- (NSInteger)powerEventCount;

/// 该档曲线每个点对应的时间戳（unix 秒），点数与曲线一一对应；没预取过返回空数组。
/// hover 读数靠它把点索引翻译成具体时刻。
- (NSArray<NSNumber *> *)cachedTimestampsForRange:(MGHistoryRange)r;

/// 缓存里的曲线，可能为空数组；调用前先 prefetchRange:
- (NSArray<NSNumber *> *)cachedSeriesForMetric:(MGMetric)m range:(MGHistoryRange)r;

/// 异步刷新某一档全部指标，完成后回调（主线程）
- (void)prefetchRange:(MGHistoryRange)r completion:(nullable void (^)(void))completion;

/// 上周同期缓存是否为空（面板切换对比开关时用来决定要不要立刻重查）
@property (nonatomic, readonly) BOOL previousSeriesCacheEmpty;

/// 上周同期曲线（只对 7 天档有意义：now-14d → now-7d，点数与本周一致）。
/// 没预取过或不是 7 天档返回空数组。
- (NSArray<NSNumber *> *)cachedPreviousSeriesForMetric:(MGMetric)m range:(MGHistoryRange)r;

/// 由缓存曲线算出的 min / avg / max（字典键：min、avg、max、count）
- (NSDictionary<NSString *, NSNumber *> *)summaryForMetric:(MGMetric)m range:(MGHistoryRange)r;

/// 每天的电池健康 / 循环记录（长期趋势，保留 365 天）
- (void)recordDailyBatteryFromSnapshot:(MGSnapshot *)s;

- (void)clearAll;

/// 库里现有样本行数（面板页脚 / 自检）
- (NSInteger)sampleCount;

/// 一行文字摘要（命令行排查用）：样本数、最早/最新时间
- (NSString *)debugSummary;

/// 「库 3.4 MB · 样本 1.2 万行」——面板历史页页脚用
- (NSString *)storageSummaryText;

/// 今日小结（自 00:00 起）：tempMax / powerMax / powerAvg / powerMin /
/// batteryFirst / batteryLast / sampleWindows，取不到为 NAN
- (NSDictionary<NSString *, NSNumber *> *)cachedTodaySummary;

/// 长期档案（异步刷新后回主线程缓存）：
///   tempMax  —— 最近 7 天每日最高 CPU 温度（缺的为 NAN，按日期升序）
///   health   —— 最近 30 天每日电池健康度（缺的为 NAN）
///   cycle / rawMax —— daily 表里最后一次记录的值（NSNumber，可能为 nil）
- (void)prefetchDailyBoardWithCompletion:(nullable void (^)(void))completion;
- (NSDictionary<NSString *, id> *)cachedDailyBoard;

/// 导出原始样本（长表：时间, 指标, 数值），Excel / Numbers 可直接透视
- (BOOL)exportToPath:(NSString *)path json:(BOOL)json error:(NSError **)error;

/// 每天一次裁剪：长时间不重启也不会突破 7 天
- (void)pruneIfNeeded;

/// 命令行自检：临时库 → 写入 → 查询 → 校验
+ (BOOL)runSelfTest;

@end

NS_ASSUME_NONNULL_END
