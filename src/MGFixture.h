//
//  MGFixture.h
//  MonitorGent
//
//  测试专用：构造一份完全确定的 MGSnapshot 与历史曲线，
//  只用于离屏渲染金标（--render-fixture）。运行路径从不调用。
//

#import <Foundation/Foundation.h>
#import "MGTypes.h"
#import "MGHistory.h"
#import "MGThrottle.h"
#import "MGAlerts.h"

NS_ASSUME_NONNULL_BEGIN

/// 字段全部写死、不含任何实时采样与时间的快照
MGSnapshot *MGFixtureSnapshot(void);

/// 九条历史曲线（各 60 点），由固定公式生成，确定性
void MGFixtureHistories(NSArray<NSNumber *> *_Nullable *_Nonnull power,
                        NSArray<NSNumber *> *_Nullable *_Nonnull temp,
                        NSArray<NSNumber *> *_Nullable *_Nonnull mem,
                        NSArray<NSNumber *> *_Nullable *_Nonnull cpuUser,
                        NSArray<NSNumber *> *_Nullable *_Nonnull cpuSystem,
                        NSArray<NSNumber *> *_Nullable *_Nonnull netDown,
                        NSArray<NSNumber *> *_Nullable *_Nonnull netUp,
                        NSArray<NSNumber *> *_Nullable *_Nonnull diskRead,
                        NSArray<NSNumber *> *_Nullable *_Nonnull diskWrite);

/// 「历史」页 fixture：13 条回看曲线（key = MGMetric），长度按范围决定。
/// 其中整机功率故意留一段 NAN 空洞，用来核对「缺数据断线」的绘制。
NSDictionary<NSNumber *, NSArray<NSNumber *> *> *MGFixtureHistorySeries(MGHistoryRange range);

/// 「历史」页 fixture：上周同期曲线（同为 13 条，与 MGFixtureHistorySeries 共用视觉节奏）
NSDictionary<NSNumber *, NSArray<NSNumber *> *> *MGFixturePreviousSeries(void);

/// 「历史」页 fixture：一个正在降频的状态（文案与数值固定）
MGThrottleState *MGFixtureThrottle(void);

/// 「历史」页 fixture：今日小结（固定数值）
NSDictionary<NSString *, NSNumber *> *MGFixtureTodaySummary(void);

/// 「历史」页 fixture：长期档案（7 天温度 / 30 天电池健康度 / 循环次数）
NSDictionary<NSString *, id> *MGFixtureDailyBoard(void);

/// 「历史」页 fixture：近 7 天每日告警条数（key = "yyyy-MM-dd"）
NSDictionary<NSString *, NSNumber *> *MGFixtureAlertDays(void);

/// 「历史」页 fixture：近 7 天每日降频秒数（key = "yyyy-MM-dd"）
NSDictionary<NSString *, NSNumber *> *MGFixtureThrottleDays(void);

/// 「历史」页 fixture：库页脚文字
NSString *MGFixtureStorageText(void);

/// 「历史」页 fixture：三条告警（时间戳固定，仅用于排版核对）
NSArray<MGAlertEvent *> *MGFixtureAlerts(void);

NS_ASSUME_NONNULL_END
