//
//  MGFixture.h
//  MonitorGent
//
//  测试专用：构造一份完全确定的 MGSnapshot 与历史曲线，
//  只用于离屏渲染金标（--render-fixture）。运行路径从不调用。
//

#import <Foundation/Foundation.h>
#import "MGTypes.h"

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

NS_ASSUME_NONNULL_END
