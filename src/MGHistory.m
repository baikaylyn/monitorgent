//
//  MGHistory.m
//  MonitorGent
//

#import "MGHistory.h"
#include <sqlite3.h>
#include <math.h>
#include <time.h>

/// 原始 1 分钟样本保留 14 天。
/// 为什么不是 7 天：7 天档只画「本周」，但「对比上周」要查 now-14d → now-7d，
/// 只留 7 天等于把上周那一段永远删掉，虚线一辈子画不出来（0.12.0 上线的当日就踩了这个坑）。
static const NSTimeInterval kMGHistoryRetention = 14 * 86400.0;
static const NSInteger kMGHistoryRetentionDays = 14;
/// 落库窗口：60 秒一行
static const NSTimeInterval kMGHistoryWindow = 60.0;

/// 曲线时间轴：与 queryLocked 里「对齐桶再等距铺点」的算法完全一致。
/// 抽成函数是为了自检能直接验它，不用等一次异步预取。
NSArray<NSNumber *> *MGHistoryTimestampArray(time_t from, NSTimeInterval bucket, NSInteger points) {
    NSMutableArray<NSNumber *> *ts = [NSMutableArray arrayWithCapacity:(NSUInteger)MAX(points, 0)];
    if (points <= 0) return ts;
    time_t step = (time_t)MAX(1.0, bucket);
    time_t aligned = from - (from % step);
    for (NSInteger i = 0; i < points; i++) {
        [ts addObject:@((double)(aligned + step * i))];
    }
    return ts;
}

NSTimeInterval MGHistoryRangeDuration(MGHistoryRange r) {
    switch (r) {
        case MGHistoryRange1H:  return 3600.0;
        case MGHistoryRange24H: return 86400.0;
        case MGHistoryRange7D:  return 7 * 86400.0;
        default: return 3600.0;
    }
}

NSTimeInterval MGHistoryRangeBucket(MGHistoryRange r) {
    switch (r) {
        case MGHistoryRange1H:  return 60.0;
        case MGHistoryRange24H: return 300.0;
        case MGHistoryRange7D:  return 1800.0;
        default: return 60.0;
    }
}

NSInteger MGHistoryRangePoints(MGHistoryRange r) {
    return (NSInteger)(MGHistoryRangeDuration(r) / MGHistoryRangeBucket(r));
}

NSString *MGHistoryRangeTitle(MGHistoryRange r) {
    switch (r) {
        case MGHistoryRange1H:  return @"1 小时";
        case MGHistoryRange24H: return @"24 小时";
        case MGHistoryRange7D:  return @"7 天";
        default: return @"1 小时";
    }
}

static const NSInteger kMGHistorySchemaVersion = 2;

@implementation MGHistory {
    sqlite3 *_db;
    dispatch_queue_t _queue;

    // 主线程累加窗口
    NSTimeInterval _winStart;
    double _sum[MGMetricCount];
    int _count[MGMetricCount];

    // 缓存：range → (metric → 曲线)
    NSMutableDictionary<NSNumber *, NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *> *_cache;

    NSString *_path;
    NSInteger _sampleCount;
    NSTimeInterval _lastPrune;          // 上次裁剪的墙钟，满 24 小时再裁一次
    NSDictionary<NSString *, NSNumber *> *_todaySummary;   // 缓存，随每次 prefetch 更新
    NSString *_dailyWrittenDay;   // 当天已写过 daily 的日期串（"2026-12-03"），跨天自动失效
    NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *_prevCache;   // 上周同期（仅 7 天档）
    NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *_tsCache;     // 各档曲线的每个点对应的时间戳
    NSDictionary<NSString *, id> *_dailyBoard;   // 长期档案缓存：7 天温度 / 30 天健康度
}

+ (instancetype)shared {
    static MGHistory *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:
                         @"Library/Application Support/MonitorGent"];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES attributes:nil error:NULL];
        s = [[MGHistory alloc] initWithDatabasePath:[dir stringByAppendingPathComponent:@"history.db"]];
        [s open];
    });
    return s;
}

- (instancetype)initWithDatabasePath:(NSString *)path {
    self = [super init];
    if (self) {
        _path = [path copy];
        _prevCache = [NSMutableDictionary dictionary];
        _tsCache = [NSMutableDictionary dictionary];
        _queue = dispatch_queue_create("com.wilkins.monitorgent.history", DISPATCH_QUEUE_SERIAL);
        _cache = [NSMutableDictionary dictionary];
        for (int r = 0; r < MGHistoryRangeCount; r++) {
            _cache[@(r)] = [NSMutableDictionary dictionary];
        }
        _winStart = [NSDate timeIntervalSinceReferenceDate];
        _lastPrune = [NSDate timeIntervalSinceReferenceDate];
    }
    return self;
}

- (NSString *)databasePath { return _path; }

#pragma mark - 打开 / 建表

- (BOOL)open {
    if (_db) return YES;

    NSString *dir = [_path stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                             withIntermediateDirectories:YES attributes:nil error:NULL];

    sqlite3 *db = NULL;
    if (sqlite3_open_v2(_path.fileSystemRepresentation, &db,
                        SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
                        NULL) != SQLITE_OK) {
        if (db) sqlite3_close(db);
        NSLog(@"[MG] 历史库打开失败：%s", sqlite3_errmsg(db));
        return NO;
    }
    _db = db;
    sqlite3_busy_timeout(_db, 2000);
    sqlite3_exec(_db, "PRAGMA journal_mode=WAL;", NULL, NULL, NULL);
    sqlite3_exec(_db, "PRAGMA synchronous=NORMAL;", NULL, NULL, NULL);

    const char *schema =
        "CREATE TABLE IF NOT EXISTS samples("
        "  ts INTEGER NOT NULL,"
        "  metric TEXT NOT NULL,"
        "  value REAL NOT NULL"
        ");"
        "CREATE INDEX IF NOT EXISTS idx_samples_metric_ts ON samples(metric, ts);"
        "CREATE TABLE IF NOT EXISTS daily("
        "  day TEXT NOT NULL,"
        "  metric TEXT NOT NULL,"
        "  value REAL NOT NULL,"
        "  PRIMARY KEY(day, metric)"
        ");"
        "CREATE TABLE IF NOT EXISTS power_events("
        "  ts INTEGER NOT NULL,"
        "  kind TEXT NOT NULL,"
        "  signature TEXT NOT NULL,"
        "  detail TEXT NOT NULL"
        ");"
        "CREATE INDEX IF NOT EXISTS idx_power_events_ts ON power_events(ts);";
    char *err = NULL;
    if (sqlite3_exec(_db, schema, NULL, NULL, &err) != SQLITE_OK) {
        NSLog(@"[MG] 历史库建表失败：%s", err ? err : "?");
        if (err) sqlite3_free(err);
        sqlite3_close(_db);
        _db = NULL;
        return NO;
    }

    // schema 版本：旧库（user_version = 0）直接视为 v1；高于当前代码的库拒绝打开，避免写坏新版本数据。
    NSInteger userVersion = 0;
    sqlite3_stmt *verStmt = NULL;
    if (sqlite3_prepare_v2(_db, "PRAGMA user_version;", -1, &verStmt, NULL) == SQLITE_OK && verStmt) {
        if (sqlite3_step(verStmt) == SQLITE_ROW) userVersion = sqlite3_column_int(verStmt, 0);
        sqlite3_finalize(verStmt);
    }
    if (userVersion > kMGHistorySchemaVersion) {
        NSLog(@"[MG] 历史库 schema 版本 %ld 高于当前支持的 %ld，拒绝打开",
              (long)userVersion, (long)kMGHistorySchemaVersion);
        sqlite3_close(_db);
        _db = NULL;
        return NO;
    }
    if (userVersion < kMGHistorySchemaVersion) {
        char verSQL[64];
        snprintf(verSQL, sizeof(verSQL), "PRAGMA user_version = %d;", (int)kMGHistorySchemaVersion);
        if (sqlite3_exec(_db, verSQL, NULL, NULL, NULL) != SQLITE_OK) {
            NSLog(@"[MG] 历史库 schema 版本写入失败");
            sqlite3_close(_db);
            _db = NULL;
            return NO;
        }
    }

    [self pruneLocked];
    _sampleCount = [self countLocked];
    return YES;
}

/// 7 天前的样本直接删；每天开机打开库时跑一次即可
- (void)pruneLocked {
    if (!_db) return;
    sqlite3_stmt *st = NULL;
    const char *sql = "DELETE FROM samples WHERE ts < ?";
    if (sqlite3_prepare_v2(_db, sql, -1, &st, NULL) == SQLITE_OK) {
        sqlite3_bind_int64(st, 1, (sqlite3_int64)(time(NULL) - (sqlite3_int64)kMGHistoryRetention));
        sqlite3_step(st);
        sqlite3_finalize(st);
    }
    const char *daily = "DELETE FROM daily WHERE day < date('now', '-365 day')";
    sqlite3_exec(_db, daily, NULL, NULL, NULL);
    sqlite3_exec(_db, "DELETE FROM power_events WHERE ts < strftime('%s','now','-30 day');", NULL, NULL, NULL);
}

/// 长时间运行的进程也要裁剪：满 24 小时清一次 7 天前的样本
- (void)pruneIfNeeded {
    if (!_db) return;
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (_lastPrune > 0 && now - _lastPrune < 86400.0) return;
    _lastPrune = now;

    dispatch_async(_queue, ^{
        [self pruneLocked];
        self->_sampleCount = [self countLocked];
    });
}

- (NSInteger)countLocked {
    if (!_db) return 0;
    sqlite3_stmt *st = NULL;
    NSInteger n = 0;
    if (sqlite3_prepare_v2(_db, "SELECT COUNT(*) FROM samples", -1, &st, NULL) == SQLITE_OK) {
        if (sqlite3_step(st) == SQLITE_ROW) n = (NSInteger)sqlite3_column_int64(st, 0);
        sqlite3_finalize(st);
    }
    return n;
}

- (NSInteger)sampleCount {
    if (![self open]) return 0;
    __block NSInteger n = 0;
    dispatch_sync(_queue, ^{
        n = [self countLocked];
    });
    return n;
}

- (void)startWithInterval:(NSTimeInterval)interval {
    [self open];
    _winStart = [NSDate timeIntervalSinceReferenceDate];
    for (int i = 0; i < MGMetricCount; i++) {
        _sum[i] = 0;
        _count[i] = 0;
    }
    NSLog(@"[MG] 历史已启用：%@", _path);
}

#pragma mark - 写入

- (void)recordSnapshot:(MGSnapshot *)s {
    if (!s || !_db) return;

    for (int i = 0; i < MGMetricCount; i++) {
        double v = MGMetricValue((MGMetric)i, s);
        if (isnan(v)) continue;
        _sum[i] += v;
        _count[i]++;
    }

    [self recordDailyBatteryFromSnapshot:s];
    [self pruneIfNeeded];

    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - _winStart < kMGHistoryWindow) return;

    // 到点：把窗口均值打包，异步写库
    NSMutableDictionary<NSString *, NSNumber *> *rows = [NSMutableDictionary dictionary];
    for (int i = 0; i < MGMetricCount; i++) {
        if (_count[i] > 0) rows[MGMetricKey((MGMetric)i)] = @(_sum[i] / _count[i]);
        _sum[i] = 0;
        _count[i] = 0;
    }
    _winStart = now;
    if (rows.count == 0) return;

    time_t ts = time(NULL);
    dispatch_async(_queue, ^{
        [self insertRowsLocked:rows ts:ts];
        [self invalidateCacheLocked];
    });
}

- (void)flush {
    if (!_db) return;
    NSMutableDictionary<NSString *, NSNumber *> *rows = [NSMutableDictionary dictionary];
    for (int i = 0; i < MGMetricCount; i++) {
        if (_count[i] > 0) rows[MGMetricKey((MGMetric)i)] = @(_sum[i] / _count[i]);
        _sum[i] = 0;
        _count[i] = 0;
    }
    _winStart = [NSDate timeIntervalSinceReferenceDate];
    if (rows.count == 0) return;

    time_t ts = time(NULL);
    dispatch_async(_queue, ^{
        [self insertRowsLocked:rows ts:ts];
        [self invalidateCacheLocked];
    });
}

- (void)insertRowsLocked:(NSDictionary<NSString *, NSNumber *> *)rows ts:(time_t)ts {
    if (!_db) return;
    sqlite3_exec(_db, "BEGIN;", NULL, NULL, NULL);
    sqlite3_stmt *st = NULL;
    if (sqlite3_prepare_v2(_db, "INSERT INTO samples(ts, metric, value) VALUES(?,?,?)",
                           -1, &st, NULL) == SQLITE_OK) {
        [rows enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSNumber *v, BOOL *stop) {
            sqlite3_reset(st);
            sqlite3_bind_int64(st, 1, (sqlite3_int64)ts);
            sqlite3_bind_text(st, 2, key.UTF8String, -1, SQLITE_TRANSIENT);
            sqlite3_bind_double(st, 3, v.doubleValue);
            sqlite3_step(st);
        }];
        sqlite3_finalize(st);
    }
    sqlite3_exec(_db, "COMMIT;", NULL, NULL, NULL);
    _sampleCount = [self countLocked];
}

/// 缓存失效：下一次 prefetch 会重新查库
- (void)invalidateCacheLocked {
    dispatch_async(dispatch_get_main_queue(), ^{
        for (NSNumber *r in self->_cache) {
            [self->_cache[r] removeAllObjects];
        }
    });
}

#pragma mark - 查询

- (void)prefetchRange:(MGHistoryRange)range completion:(void (^)(void))completion {
    if (![self open]) {
        if (completion) dispatch_async(dispatch_get_main_queue(), completion);
        return;
    }
    NSTimeInterval bucket = MGHistoryRangeBucket(range);
    NSInteger points = MGHistoryRangePoints(range);
    time_t to = time(NULL);
    time_t from = to - (time_t)MGHistoryRangeDuration(range);

    dispatch_async(_queue, ^{
        NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *out = [NSMutableDictionary dictionary];
        for (int i = 0; i < MGMetricCount; i++) {
            NSArray *series = [self queryLocked:MGMetricKey((MGMetric)i)
                                          from:from to:to bucket:bucket points:points];
            out[@(i)] = series;
        }
        // 7 天档顺手把「上周同期」也查出来：同一张 336 点曲线，向前平移 7 天。
        // 放在同一个后台块里，比另开一次查询省一半 SQL。
        NSMutableDictionary<NSNumber *, NSArray<NSNumber *> *> *prev = nil;
        if (range == MGHistoryRange7D) {
            time_t pTo = to - (time_t)(7 * 86400.0);
            time_t pFrom = pTo - (time_t)MGHistoryRangeDuration(range);
            prev = [NSMutableDictionary dictionary];
            for (int i = 0; i < MGMetricCount; i++) {
                prev[@(i)] = [self queryLocked:MGMetricKey((MGMetric)i)
                                          from:pFrom to:pTo bucket:bucket points:points];
            }
        }
        // 每个点对应的真实时间戳：与 queryLocked 对齐桶的方式完全一致，
        // hover 读数要靠它把「第 i 个点」翻译成具体时刻。
        NSArray<NSNumber *> *ts = MGHistoryTimestampArray(from, bucket, points);

        NSDictionary<NSString *, NSNumber *> *today = [self todaySummaryLocked];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_cache[@(range)] = [out mutableCopy];
            self->_tsCache[@(range)] = [ts copy];
            if (prev) self->_prevCache = prev;
            self->_todaySummary = today;
            if (completion) completion();
        });
    });
}

/// 按 bucket 聚合；没有数据的桶填 NAN，曲线在那儿断开而不是被拉平
- (NSArray<NSNumber *> *)queryLocked:(NSString *)metric
                                from:(time_t)from to:(time_t)to
                              bucket:(NSTimeInterval)bucket points:(NSInteger)points {
    if (!_db || !metric.length) return @[];

    NSMutableDictionary<NSNumber *, NSNumber *> *buckets = [NSMutableDictionary dictionary];
    sqlite3_stmt *st = NULL;
    const char *sql =
        "SELECT (ts / ?1) * ?1 AS b, AVG(value) FROM samples "
        "WHERE metric = ?2 AND ts >= ?3 AND ts <= ?4 GROUP BY b ORDER BY b";
    if (sqlite3_prepare_v2(_db, sql, -1, &st, NULL) != SQLITE_OK) return @[];
    sqlite3_bind_int64(st, 1, (sqlite3_int64)MAX(1.0, bucket));
    sqlite3_bind_text(st, 2, metric.UTF8String, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(st, 3, (sqlite3_int64)from);
    sqlite3_bind_int64(st, 4, (sqlite3_int64)to);

    while (sqlite3_step(st) == SQLITE_ROW) {
        sqlite3_int64 b = sqlite3_column_int64(st, 0);
        double v = sqlite3_column_double(st, 1);
        buckets[@((long long)b)] = @(v);
    }
    sqlite3_finalize(st);

    // 补成等距时间轴：从 from 开始按 bucket 走，缺的填 NAN
    NSMutableArray<NSNumber *> *series = [NSMutableArray arrayWithCapacity:(NSUInteger)points];
    time_t aligned = from - ((time_t)bucket ? (from % (time_t)bucket) : 0);
    for (NSInteger i = 0; i < points; i++) {
        time_t t = aligned + (time_t)bucket * i;
        NSNumber *v = buckets[@((long long)t)];
        [series addObject:v ?: @(NAN)];
    }
    return series;
}

- (BOOL)previousSeriesCacheEmpty {
    return _prevCache.count == 0;
}

- (NSArray<NSNumber *> *)cachedPreviousSeriesForMetric:(MGMetric)m range:(MGHistoryRange)r {
    if (r != MGHistoryRange7D) return @[];
    return _prevCache[@(m)] ?: @[];
}

- (NSArray<NSNumber *> *)cachedTimestampsForRange:(MGHistoryRange)r {
    return _tsCache[@(r)] ?: @[];
}

- (NSArray<NSNumber *> *)cachedSeriesForMetric:(MGMetric)m range:(MGHistoryRange)r {
    NSMutableDictionary *d = _cache[@(r)];
    NSArray *a = d[@(m)];
    return a ?: @[];
}

- (NSDictionary<NSString *, NSNumber *> *)summaryForMetric:(MGMetric)m range:(MGHistoryRange)r {
    NSArray<NSNumber *> *series = [self cachedSeriesForMetric:m range:r];
    double mn = NAN, mx = NAN, sum = 0;
    int n = 0;
    for (NSNumber *num in series) {
        double v = num.doubleValue;
        if (isnan(v)) continue;
        if (isnan(mn) || v < mn) mn = v;
        if (isnan(mx) || v > mx) mx = v;
        sum += v;
        n++;
    }
    return @{
        @"min": @(mn),
        @"avg": @(n ? sum / n : NAN),
        @"max": @(mx),
        @"count": @(n),
    };
}

#pragma mark - 今日小结 / 存储 / 导出

- (NSDictionary<NSString *, NSNumber *> *)todaySummaryLocked {
    NSMutableDictionary<NSString *, NSNumber *> *out = [NSMutableDictionary dictionary];
    if (!_db) return out;

    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDate *midnight = [cal startOfDayForDate:[NSDate date]];
    time_t from = (time_t)[midnight timeIntervalSince1970];

    sqlite3_stmt *st = NULL;
    const char *sql = "SELECT metric, COUNT(*), MIN(value), MAX(value), AVG(value) "
                      "FROM samples WHERE ts >= ?1 GROUP BY metric";
    if (sqlite3_prepare_v2(_db, sql, -1, &st, NULL) != SQLITE_OK) return out;
    sqlite3_bind_int64(st, 1, (sqlite3_int64)from);

    double tempMax = NAN, powerMax = NAN, powerMin = NAN, powerAvg = NAN;
    NSInteger windows = 0;
    while (sqlite3_step(st) == SQLITE_ROW) {
        const unsigned char *m = sqlite3_column_text(st, 0);
        if (!m) continue;
        NSString *metric = [NSString stringWithUTF8String:(const char *)m];
        double mn = sqlite3_column_double(st, 2);
        double mx = sqlite3_column_double(st, 3);
        double av = sqlite3_column_double(st, 4);
        if ([metric isEqualToString:MGMetricKey(MGMetricCPUTemp)]) tempMax = mx;
        if ([metric isEqualToString:MGMetricKey(MGMetricPower)]) {
            powerMax = mx; powerMin = mn; powerAvg = av;
            windows = (NSInteger)sqlite3_column_int64(st, 1);
        }
    }
    sqlite3_finalize(st);

    // 电量：今日第一条与最后一条之差
    double first = NAN, last = NAN;
    const char *edge = "SELECT value FROM samples WHERE metric = ?1 AND ts >= ?2 "
                       "ORDER BY ts %s LIMIT 1";
    for (int pass = 0; pass < 2; pass++) {
        char sqlbuf[128];
        snprintf(sqlbuf, sizeof(sqlbuf), edge, pass == 0 ? "ASC" : "DESC");
        sqlite3_stmt *e = NULL;
        if (sqlite3_prepare_v2(_db, sqlbuf, -1, &e, NULL) == SQLITE_OK) {
            sqlite3_bind_text(e, 1, MGMetricKey(MGMetricBattery).UTF8String, -1, SQLITE_TRANSIENT);
            sqlite3_bind_int64(e, 2, (sqlite3_int64)from);
            if (sqlite3_step(e) == SQLITE_ROW) {
                double v = sqlite3_column_double(e, 0);
                if (pass == 0) first = v; else last = v;
            }
            sqlite3_finalize(e);
        }
    }

    // ---- 昨日同时段（00:00 → 现在往前推一天），给「今日小结」做同比 ----
    // 只比同一段钟点内的时间窗，否则「今天半天」会被拿来对「昨天全天」。
    double yTempMax = NAN, yPowerAvg = NAN;
    sqlite3_int64 yTempCount = 0, yPowerCount = 0;
    sqlite3_int64 yMinutes = 0;
    {
        time_t nowTs = (time_t)[[NSDate date] timeIntervalSince1970];
        time_t yFrom = from - 86400, yTo = nowTs - 86400;
        sqlite3_stmt *ys = NULL;
        // COUNT(DISTINCT ts/60)：昨天这段时间里「有多少分钟真的有采样」。
        // 只看首尾跨度会被睡眠/关机造成的空洞骗过去，按分钟数算才是真实覆盖率。
        const char *ysql = "SELECT COUNT(*), COUNT(DISTINCT (ts / 60)), MIN(ts), MAX(ts), "
                           "MAX(value), AVG(value) "
                           "FROM samples WHERE metric = ?1 AND ts >= ?2 AND ts < ?3";
        if (yTo > yFrom && sqlite3_prepare_v2(_db, ysql, -1, &ys, NULL) == SQLITE_OK) {
            NSArray<NSString *> *keys = @[MGMetricKey(MGMetricCPUTemp), MGMetricKey(MGMetricPower)];
            for (NSString *key in keys) {
                sqlite3_reset(ys);
                sqlite3_bind_text(ys, 1, key.UTF8String, -1, SQLITE_TRANSIENT);
                sqlite3_bind_int64(ys, 2, (sqlite3_int64)yFrom);
                sqlite3_bind_int64(ys, 3, (sqlite3_int64)yTo);
                if (sqlite3_step(ys) != SQLITE_ROW) continue;
                sqlite3_int64 n = sqlite3_column_int64(ys, 0);
                if (n <= 0) continue;
                sqlite3_int64 minutes = sqlite3_column_int64(ys, 1);
                if (minutes > yMinutes) yMinutes = minutes;
                if ([key isEqualToString:MGMetricKey(MGMetricCPUTemp)]) {
                    yTempCount = n;
                    yTempMax = sqlite3_column_double(ys, 4);
                } else {
                    yPowerCount = n;
                    yPowerAvg = sqlite3_column_double(ys, 5);
                }
            }
            sqlite3_finalize(ys);
        }
        // 覆盖率 = 昨日有采样的分钟数 / 今天已经走过的分钟数。
        // 覆盖率低说明那段时间库还没开始记、或机器在睡眠，此时宁可不说，也不给错结论。
        double windowMin = ((double)(time_t)[[NSDate date] timeIntervalSince1970] - (double)from) / 60.0;
        double cover = 0;
        if (windowMin >= 5) cover = MIN(1.0, (double)yMinutes / windowMin);
        out[@"prevTempMax"] = @(yTempMax);
        out[@"prevPowerAvg"] = @(yPowerAvg);
        out[@"prevCoverage"] = @(cover);
        out[@"prevTempCount"] = @(yTempCount);
        out[@"prevPowerCount"] = @(yPowerCount);
    }

    out[@"tempMax"] = @(tempMax);
    out[@"powerMax"] = @(powerMax);
    out[@"powerMin"] = @(powerMin);
    out[@"powerAvg"] = @(powerAvg);
    out[@"batteryFirst"] = @(first);
    out[@"batteryLast"] = @(last);
    out[@"sampleWindows"] = @(windows);
    return out;
}

- (NSDictionary<NSString *, NSNumber *> *)cachedTodaySummary {
    return _todaySummary ?: @{};
}

- (NSString *)storageSummaryText {
    // WAL 模式下新增的行先落在 -wal 里，主库文件本身可能还很小；
    // 只统计 .db 会显示成「库 4 KB」，与实际占用差两个数量级，所以三个文件一起加。
    NSFileManager *fm = [NSFileManager defaultManager];
    double bytes = 0;
    NSArray<NSString *> *suffixes = @[@"", @"-wal", @"-shm"];
    for (NSString *suf in suffixes) {
        NSDictionary *d = [fm attributesOfItemAtPath:[_path stringByAppendingString:suf] error:NULL];
        if (d[NSFileSize]) bytes += [d[NSFileSize] doubleValue];
    }
    NSInteger rows = _sampleCount;
    NSString *size = bytes < 1024 * 1024
        ? [NSString stringWithFormat:@"%.0f KB", bytes / 1024.0]
        : [NSString stringWithFormat:@"%.1f MB", bytes / 1048576.0];
    if (rows <= 0) return [NSString stringWithFormat:@"库 %@ · 还没有样本", size];
    NSString *rowText = rows >= 10000
        ? [NSString stringWithFormat:@"%.1f 万行", rows / 10000.0]
        : [NSString stringWithFormat:@"%ld 行", (long)rows];
    return [NSString stringWithFormat:@"库 %@ · 样本 %@ · 保留 %ld 天",
            size, rowText, (long)kMGHistoryRetentionDays];
}

- (BOOL)exportToPath:(NSString *)path json:(BOOL)json error:(NSError **)error {
    if (![self open]) {
        if (error) *error = [NSError errorWithDomain:@"MGHistory" code:1
                                            userInfo:@{NSLocalizedDescriptionKey: @"历史库打不开"}];
        return NO;
    }

    __block NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
    dispatch_sync(_queue, ^{
        if (!self->_db) return;
        sqlite3_stmt *st = NULL;
        if (sqlite3_prepare_v2(self->_db, "SELECT ts, metric, value FROM samples ORDER BY ts",
                               -1, &st, NULL) != SQLITE_OK) return;
        while (sqlite3_step(st) == SQLITE_ROW) {
            [rows addObject:@{
                @"ts": @(sqlite3_column_int64(st, 0)),
                @"metric": [NSString stringWithUTF8String:(const char *)sqlite3_column_text(st, 1)] ?: @"",
                @"value": @(sqlite3_column_double(st, 2)),
            }];
        }
        sqlite3_finalize(st);
    });

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd HH:mm:ss";

    if (json) {
        NSMutableArray *out = [NSMutableArray arrayWithCapacity:rows.count];
        for (NSDictionary *r in rows) {
            [out addObject:@{
                @"time": [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:[r[@"ts"] doubleValue]]],
                @"metric": r[@"metric"],
                @"value": r[@"value"],
            }];
        }
        NSData *data = [NSJSONSerialization dataWithJSONObject:out
                                                       options:NSJSONWritingPrettyPrinted
                                                         error:error];
        return data ? [data writeToFile:path atomically:YES] : NO;
    }

    NSMutableString *csv = [NSMutableString stringWithString:@"时间,指标,数值\n"];
    for (NSDictionary *r in rows) {
        [csv appendFormat:@"%@,%@,%.4f\n",
            [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:[r[@"ts"] doubleValue]]],
            r[@"metric"], [r[@"value"] doubleValue]];
    }
    return [csv writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:error];
}

#pragma mark - 每日电池记录

- (void)recordDailyBatteryFromSnapshot:(MGSnapshot *)s {
    // 无电池机型直接跳过
    if (s.battery.percent < 0) return;

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd";
    NSString *day = [df stringFromDate:[NSDate date]];
    if ([day isEqualToString:(_dailyWrittenDay ?: @"")]) return;
    _dailyWrittenDay = day;

    NSMutableDictionary<NSString *, NSNumber *> *rows = [NSMutableDictionary dictionary];
    if (s.battery.healthPercent > 0) rows[@"batteryhealth"] = @(s.battery.healthPercent);
    if (s.battery.cycleCount > 0) rows[@"cyclecount"] = @(s.battery.cycleCount);
    if (s.battery.rawMaxCapacity > 0) rows[@"rawmax"] = @(s.battery.rawMaxCapacity);
    if (rows.count == 0) return;

    dispatch_async(_queue, ^{
        if (!self->_db) return;
        sqlite3_stmt *st = NULL;
        const char *sql = "INSERT OR REPLACE INTO daily(day, metric, value) VALUES(?,?,?)";
        if (sqlite3_prepare_v2(self->_db, sql, -1, &st, NULL) != SQLITE_OK) return;
        [rows enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSNumber *v, BOOL *stop) {
            sqlite3_reset(st);
            sqlite3_bind_text(st, 1, day.UTF8String, -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 2, k.UTF8String, -1, SQLITE_TRANSIENT);
            sqlite3_bind_double(st, 3, v.doubleValue);
            sqlite3_step(st);
        }];
        sqlite3_finalize(st);
    });
}

#pragma mark - 长期档案（7 天热力 / 30 天电池）

/// 最近 n 天（含今天）的日期串，升序
static NSArray<NSString *> *MGLastDayStrings(NSInteger n) {
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd";
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDate *today = [cal startOfDayForDate:[NSDate date]];
    NSMutableArray<NSString *> *out = [NSMutableArray arrayWithCapacity:(NSUInteger)n];
    for (NSInteger i = n - 1; i >= 0; i--) {
        NSDate *d = [cal dateByAddingUnit:NSCalendarUnitDay value:-i toDate:today options:0];
        [out addObject:[df stringFromDate:d ?: today]];
    }
    return out;
}

/// 最近 7 天每日最高 CPU 温度；没数据的天填 NAN
- (NSArray<NSNumber *> *)weeklyTempMaxLocked:(NSInteger)days {
    NSArray<NSString *> *dayStrs = MGLastDayStrings(days);
    if (!_db || dayStrs.count == 0) return @[];

    NSMutableDictionary<NSString *, NSNumber *> *map = [NSMutableDictionary dictionary];
    sqlite3_stmt *st = NULL;
    const char *sql =
        "SELECT date(ts, 'unixepoch', 'localtime') AS d, MAX(value) FROM samples "
        "WHERE metric = ?1 AND ts >= ?2 GROUP BY d";
    if (sqlite3_prepare_v2(_db, sql, -1, &st, NULL) == SQLITE_OK) {
        NSString *key = MGMetricKey(MGMetricCPUTemp);
        sqlite3_bind_text(st, 1, key.UTF8String, -1, SQLITE_TRANSIENT);
        sqlite3_bind_int64(st, 2, (sqlite3_int64)[[NSDate dateWithTimeIntervalSinceNow:
                              -(days + 1) * 86400.0] timeIntervalSince1970]);
        while (sqlite3_step(st) == SQLITE_ROW) {
            const char *d = (const char *)sqlite3_column_text(st, 0);
            if (!d) continue;
            map[[NSString stringWithUTF8String:d]] = @(sqlite3_column_double(st, 1));
        }
        sqlite3_finalize(st);
    }
    NSMutableArray<NSNumber *> *out = [NSMutableArray arrayWithCapacity:(NSUInteger)days];
    for (NSString *day in dayStrs) {
        [out addObject:map[day] ?: @(NAN)];
    }
    return out;
}

/// daily 表某指标最近 days 天的值（缺的填 NAN，按日期升序）
- (NSArray<NSNumber *> *)dailySeriesLocked:(NSString *)metric days:(NSInteger)days {
    NSArray<NSString *> *dayStrs = MGLastDayStrings(days);
    if (!_db || dayStrs.count == 0) return @[];

    NSMutableDictionary<NSString *, NSNumber *> *map = [NSMutableDictionary dictionary];
    sqlite3_stmt *st = NULL;
    const char *sql = "SELECT day, value FROM daily WHERE metric = ?1 AND day >= ?2";
    if (sqlite3_prepare_v2(_db, sql, -1, &st, NULL) == SQLITE_OK) {
        sqlite3_bind_text(st, 1, metric.UTF8String, -1, SQLITE_TRANSIENT);
        sqlite3_bind_text(st, 2, dayStrs.firstObject.UTF8String, -1, SQLITE_TRANSIENT);
        while (sqlite3_step(st) == SQLITE_ROW) {
            const char *d = (const char *)sqlite3_column_text(st, 0);
            if (!d) continue;
            map[[NSString stringWithUTF8String:d]] = @(sqlite3_column_double(st, 1));
        }
        sqlite3_finalize(st);
    }
    NSMutableArray<NSNumber *> *out = [NSMutableArray arrayWithCapacity:(NSUInteger)days];
    for (NSString *day in dayStrs) {
        [out addObject:map[day] ?: @(NAN)];
    }
    return out;
}

/// daily 表里某指标的最后一个值（循环次数这类只关心最新值的指标）
- (NSNumber *)latestDailyLocked:(NSString *)metric {
    if (!_db) return nil;
    sqlite3_stmt *st = NULL;
    const char *sql = "SELECT value FROM daily WHERE metric = ?1 ORDER BY day DESC LIMIT 1";
    NSNumber *out = nil;
    if (sqlite3_prepare_v2(_db, sql, -1, &st, NULL) == SQLITE_OK) {
        sqlite3_bind_text(st, 1, metric.UTF8String, -1, SQLITE_TRANSIENT);
        if (sqlite3_step(st) == SQLITE_ROW) out = @(sqlite3_column_double(st, 0));
        sqlite3_finalize(st);
    }
    return out;
}

- (void)prefetchDailyBoardWithCompletion:(void (^)(void))completion {
    if (![self open]) {
        if (completion) dispatch_async(dispatch_get_main_queue(), completion);
        return;
    }
    dispatch_async(_queue, ^{
        NSMutableDictionary<NSString *, id> *board = [NSMutableDictionary dictionary];
        board[@"tempMax"] = [self weeklyTempMaxLocked:7] ?: @[];
        board[@"health"] = [self dailySeriesLocked:@"batteryhealth" days:30] ?: @[];
        NSNumber *cycle = [self latestDailyLocked:@"cyclecount"];
        NSNumber *rawMax = [self latestDailyLocked:@"rawmax"];
        // 「本周最热的一刻」：峰值发生在哪一刻，比只报一个数字更有信息量
        // 与「近 7 天」柱子的窗口对齐：今天往前第 6 天的 00:00 起，
        // 不能用「now - 7×86400」，否则第一根柱子前半天的峰值会被排除，标题与柱子对不上
        NSDate *midnight = [[NSCalendar currentCalendar] startOfDayForDate:[NSDate date]];
        time_t winFrom = (time_t)[midnight timeIntervalSince1970] - 6 * 86400;
        NSArray<NSNumber *> *peak = [self peakSampleLocked:MGMetricKey(MGMetricCPUTemp) from:winFrom];
        if (peak.count == 2) {
            board[@"tempPeakTs"] = peak[0];
            board[@"tempPeakValue"] = peak[1];
        }
        if (cycle) board[@"cycle"] = cycle;
        if (rawMax) board[@"rawMax"] = rawMax;

        dispatch_async(dispatch_get_main_queue(), ^{
            self->_dailyBoard = [board copy];
            if (completion) completion();
        });
    });
}

/// 某指标自 from 起的单点峰值（返回 @[ts, value]；没数据返回空数组）
- (NSArray<NSNumber *> *)peakSampleLocked:(NSString *)metric from:(time_t)from {
    if (!_db || !metric.length) return @[];
    sqlite3_stmt *st = NULL;
    const char *sql = "SELECT ts, value FROM samples WHERE metric = ?1 AND ts >= ?2 "
                      "ORDER BY value DESC LIMIT 1";
    if (sqlite3_prepare_v2(_db, sql, -1, &st, NULL) != SQLITE_OK) return @[];
    sqlite3_bind_text(st, 1, metric.UTF8String, -1, SQLITE_TRANSIENT);
    sqlite3_bind_int64(st, 2, (sqlite3_int64)from);
    NSArray<NSNumber *> *out = @[];
    if (sqlite3_step(st) == SQLITE_ROW) {
        out = @[@((double)sqlite3_column_int64(st, 0)), @(sqlite3_column_double(st, 1))];
    }
    sqlite3_finalize(st);
    return out;
}

- (NSDictionary<NSString *, id> *)cachedDailyBoard {
    return _dailyBoard ?: @{};
}

#pragma mark - 清理

- (NSString *)debugSummary {
    if (![self open]) return @"打不开历史库";
    __block NSInteger count = 0;
    __block time_t oldest = 0, newest = 0;
    dispatch_sync(_queue, ^{
        if (!self->_db) return;
        sqlite3_stmt *st = NULL;
        if (sqlite3_prepare_v2(self->_db, "SELECT COUNT(*), MIN(ts), MAX(ts) FROM samples",
                               -1, &st, NULL) == SQLITE_OK) {
            if (sqlite3_step(st) == SQLITE_ROW) {
                count = (NSInteger)sqlite3_column_int64(st, 0);
                oldest = (time_t)sqlite3_column_int64(st, 1);
                newest = (time_t)sqlite3_column_int64(st, 2);
            }
            sqlite3_finalize(st);
        }
    });
    __block NSDictionary<NSString *, NSNumber *> *today = nil;
    __block NSArray<NSNumber *> *week = nil;
    dispatch_sync(_queue, ^{
        today = [self todaySummaryLocked];
        week = [self weeklyTempMaxLocked:7];
    });
    if (count == 0) return [NSString stringWithFormat:@"库=%@  暂无样本", self.databasePath];

    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"MM-dd HH:mm";
    NSString *a = [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:oldest]];
    NSString *b = [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:newest]];
    NSString *storage = [self storageSummaryText];
    NSString *summary = @"今日小结=空";
    if (today.count) {
        summary = [NSString stringWithFormat:@"今日 最高温 %.1f°C · 最高功率 %.1fW · 平均 %.1fW · 电量 %.0f→%.0f%% · %ld 窗口",
                   today[@"tempMax"].doubleValue, today[@"powerMax"].doubleValue,
                   today[@"powerAvg"].doubleValue,
                   today[@"batteryFirst"].doubleValue, today[@"batteryLast"].doubleValue,
                   (long)today[@"sampleWindows"].integerValue];
        // 同比口径是否可用：覆盖率不足时面板会直接说「样本不足」，这里把数字打出来便于核对
        summary = [summary stringByAppendingFormat:@" · 昨日同比覆盖 %.0f%%",
                   today[@"prevCoverage"].doubleValue * 100.0];
    }
    NSMutableString *w = [NSMutableString stringWithString:@"近 7 天最高温 "];
    for (NSNumber *n in week) {
        [w appendFormat:@"%@ ", isnan(n.doubleValue) ? @"—" : [NSString stringWithFormat:@"%.0f", n.doubleValue]];
    }
    return [NSString stringWithFormat:@"库=%@  样本 %ld 行  %@ → %@\n%@\n%@\n%@",
            self.databasePath, (long)count, a, b, storage, summary, w];
}

- (BOOL)recordPowerEventKind:(NSString *)kind signature:(NSString *)signature detail:(NSString *)detail {
    if (![self open]) return NO;
    __block BOOL ok = NO;
    time_t ts = time(NULL);
    dispatch_sync(_queue, ^{
        if (!self->_db) return;
        sqlite3_stmt *st = NULL;
        const char *sql = "INSERT INTO power_events(ts, kind, signature, detail) VALUES(?,?,?,?);";
        if (sqlite3_prepare_v2(self->_db, sql, -1, &st, NULL) == SQLITE_OK) {
            sqlite3_bind_int64(st, 1, (sqlite3_int64)ts);
            sqlite3_bind_text(st, 2, kind.UTF8String ?: "", -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 3, signature.UTF8String ?: "", -1, SQLITE_TRANSIENT);
            sqlite3_bind_text(st, 4, detail.UTF8String ?: "", -1, SQLITE_TRANSIENT);
            ok = (sqlite3_step(st) == SQLITE_DONE);
            sqlite3_finalize(st);
        }
    });
    return ok;
}

- (NSInteger)powerEventCount {
    if (![self open]) return -1;
    __block NSInteger count = 0;
    dispatch_sync(_queue, ^{
        if (!self->_db) return;
        sqlite3_stmt *st = NULL;
        if (sqlite3_prepare_v2(self->_db, "SELECT COUNT(*) FROM power_events;", -1, &st, NULL) == SQLITE_OK) {
            if (sqlite3_step(st) == SQLITE_ROW) count = (NSInteger)sqlite3_column_int64(st, 0);
            sqlite3_finalize(st);
        }
    });
    return count;
}

- (void)clearAll {
    if (![self open]) return;
    dispatch_sync(_queue, ^{
        sqlite3_exec(self->_db, "DELETE FROM samples;", NULL, NULL, NULL);
        sqlite3_exec(self->_db, "DELETE FROM daily;", NULL, NULL, NULL);
        sqlite3_exec(self->_db, "DELETE FROM power_events;", NULL, NULL, NULL);
        sqlite3_exec(self->_db, "VACUUM;", NULL, NULL, NULL);
        self->_sampleCount = 0;
    });
    [_cache removeAllObjects];
    for (int r = 0; r < MGHistoryRangeCount; r++) _cache[@(r)] = [NSMutableDictionary dictionary];
    NSLog(@"[MG] 历史已清空");
}

#pragma mark - 自检

+ (BOOL)runSelfTest {
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"mg-history-%d.db", getpid()]];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];

    MGHistory *h = [[MGHistory alloc] initWithDatabasePath:tmp];
    if (![h open]) {
        printf("历史自检: ✗ 打不开库\n");
        return NO;
    }

    // 直接灌 180 分钟的确定性样本（power = 10 + i/10）
    time_t now = time(NULL);
    BOOL ok = YES;
    for (int i = 0; i < 180; i++) {
        NSDictionary *row = @{@"power": @(10.0 + i / 10.0)};
        [h insertRowsLocked:row ts:now - 60 * (180 - i)];
    }

    __block NSArray<NSNumber *> *series = nil;
    dispatch_sync(h->_queue, ^{
        series = [h queryLocked:@"power" from:now - 3600 to:now
                         bucket:60 points:MGHistoryRangePoints(MGHistoryRange1H)];
    });

    NSInteger real = 0;
    double sum = 0;
    for (NSNumber *n in series) {
        if (!isnan(n.doubleValue)) { real++; sum += n.doubleValue; }
    }
    NSLog(@"[MG] 历史自检：%ld 点中有效 %ld 点，均值 %.2f",
          (long)series.count, (long)real, real ? sum / real : 0);

    // 时间轴自检：点数与曲线一致、首点对齐到桶、相邻等距
    {
        NSArray<NSNumber *> *ts = MGHistoryTimestampArray(now - 3600, 60,
                                                          MGHistoryRangePoints(MGHistoryRange1H));
        double stepOk = 1, alignOk = 1;
        if (ts.count != (NSUInteger)MGHistoryRangePoints(MGHistoryRange1H)) stepOk = 0;
        for (NSUInteger i = 1; i < ts.count; i++) {
            if (fabs(ts[i].doubleValue - ts[i - 1].doubleValue - 60.0) > 0.001) stepOk = 0;
        }
        double first = ts.count ? ts[0].doubleValue : 0;
        if (fmod(first, 60.0) > 0.001 && fmod(first, 60.0) < 59.999) alignOk = 0;
        if (!stepOk || !alignOk) {
            printf("历史自检: ✗ 时间轴不对（点数 %lu，首点 %.0f）\n",
                   (unsigned long)ts.count, first);
            ok = NO;
        }
    }

    if (series.count != MGHistoryRangePoints(MGHistoryRange1H)) {
        printf("历史自检: ✗ 点数不对（%ld）\n", (long)series.count);
        ok = NO;
    }
    // 1 小时 = 60 个 1 分钟桶，灌的是连续 180 分钟数据，这一档应当桶桶有值
    if (real < 55) {
        printf("历史自检: ✗ 1 小时档有效点太少（%ld/60）\n", (long)real);
        ok = NO;
    }

    // 24 小时档：288 个 5 分钟桶，只有最近 180 分钟有数据，所以只核对点数与断线
    __block NSArray<NSNumber *> *day = nil;
    dispatch_sync(h->_queue, ^{
        day = [h queryLocked:@"power" from:now - 86400 to:now
                      bucket:300 points:MGHistoryRangePoints(MGHistoryRange24H)];
    });
    NSInteger dayReal = 0;
    for (NSNumber *n in day) if (!isnan(n.doubleValue)) dayReal++;
    if (day.count != MGHistoryRangePoints(MGHistoryRange24H)) {
        printf("历史自检: ✗ 24 小时档点数不对（%ld）\n", (long)day.count);
        ok = NO;
    }
    if (dayReal < 30 || dayReal >= day.count) {
        printf("历史自检: ✗ 24 小时档应当「部分有值」（%ld/%ld）\n", (long)dayReal, (long)day.count);
        ok = NO;
    }
    if ([h sampleCount] != 180) {
        printf("历史自检: ✗ 样本数不对（%ld）\n", (long)[h sampleCount]);
        ok = NO;
    }

    printf("历史自检: %s  库=%s  样本=%ld\n", ok ? "✓ 通过" : "✗ 失败",
           tmp.lastPathComponent.UTF8String, (long)[h sampleCount]);
    // 电源事件表（schema v2）：写入后应能立即读到
    BOOL evOk = [h recordPowerEventKind:@"reverse_power" signature:@"2" detail:@"USB-C @2 Source+External"];
    NSInteger evCount = [h powerEventCount];
    if (!evOk || evCount != 1) {
        printf("历史自检: ✗ 电源事件写入/计数错误（ok=%d count=%ld）\n", evOk, (long)evCount);
        ok = NO;
    } else {
        printf("历史自检: ✓ 电源事件立即可读（power_events=1）\n");
    }
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    return ok;
}

@end
