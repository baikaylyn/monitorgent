//
//  MGUpdate.m
//  MonitorGent
//

#import "MGUpdate.h"
#import <AppKit/AppKit.h>

// 不用 api.github.com：未登录的 API 是按出口 IP 算 60 次/小时的，家宽、公司网、公共 WiFi
// 很容易被人先把额度用完（实测本机直接 403 rate limited）。
// /releases/latest 是普通网页跳转，不受这个限制，落到 /releases/tag/vX 就能拿到版本号。
static NSString *const kMGReleaseLatestURL = @"https://github.com/baikaylyn/monitorgent/releases/latest";
// 国内网络直连 github.com 经常超时，用它兜底查最新 tag（jsDelivr 的 GitHub 数据接口，国内可直连）
static NSString *const kMGJsdelivrVersionsURL = @"https://data.jsdelivr.com/v1/packages/gh/baikaylyn/monitorgent";
// GitHub REST API：不依赖 github.com 网页跳转，但未登录按出口 IP 限 60 次/小时，
// 因此只作为三路并行源之一；403/限流不影响另外两路。
static NSString *const kMGReleaseApiURL = @"https://api.github.com/repos/baikaylyn/monitorgent/releases/latest";
// 更新包直连失败时依次尝试的镜像（必须支持 /https://github.com/... 前缀形式）
static NSArray<NSString *> *MGDownloadMirrorPrefixes(void) {
    return @[@"https://gh-proxy.com/", @"https://ghfast.top/", @"https://ghproxy.net/"];
}
static NSString *const kMGUpdateCacheKey = @"MGUpdateCache";     // {version, tag, url, at}

@interface MGUpdate () <NSURLSessionDownloadDelegate, NSURLSessionDelegate>
+ (BOOL)isPlainVersionString:(NSString *)v;
+ (nullable NSString *)stableVersionFromTag:(NSString *)tag;
+ (nullable NSDictionary<NSString *, NSString *> *)latestEntryFromJsdelivrData:(NSData *)data;
+ (nullable NSString *)assetURLStringFromReleaseHTML:(NSData *)data version:(NSString *)version;
+ (NSArray<NSURL *> *)downloadCandidateURLsForPrimaryURL:(nullable NSString *)primaryURL
                                                     tag:(NSString *)tag
                                                 version:(NSString *)version;
@end

/// 把任意字符串安全地放进单引号 shell 参数（路径里可能有空格、单引号、$ 等）
static NSString *MGShellQuote(NSString *s) {
    NSString *escaped = [s stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"];
    return [NSString stringWithFormat:@"'%@'", escaped];
}

@implementation MGUpdate {
    MGUpdateStatus _status;
    NSString *_latestVersion;     // 纯版本号 0.19.0
    NSString *_latestTag;         // 发布 tag v0.19.0
    NSString *_downloadURL;       // release 页面（缓存用，UI 不显示）
    NSString *_updateNote;        // 下载量 / 失败原因
    double _progress;
    NSURLSession *_session;
    NSURLSession *_dlSession;
    NSTimeInterval _lastProgressNotify;
    NSUInteger _checkGen;            // 多次检查时只认最新一次的结果
    BOOL _checkResolved;
    NSArray<NSURL *> *_downloadCandidates;   // 直连 + 多镜像候选队列
    NSUInteger _downloadIndex;
}

+ (instancetype)shared {
    static MGUpdate *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [[MGUpdate alloc] init]; });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _status = MGUpdateStatusIdle;
        _session = [NSURLSession sessionWithConfiguration:
                    [NSURLSessionConfiguration ephemeralSessionConfiguration]];
        [self loadCache];
    }
    return self;
}

- (NSString *)currentVersion {
    NSString *v = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    return v.length ? v : @"0";
}

#pragma mark - 缓存

- (void)loadCache {
    NSDictionary *c = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kMGUpdateCacheKey];
    if (!c) return;
    NSString *v = c[@"version"], *u = c[@"url"], *tag = c[@"tag"];
    if (!v.length) return;
    _latestVersion = v;
    _downloadURL = u;
    _latestTag = tag.length ? tag : [@"v" stringByAppendingString:v];
    _status = [MGUpdate isVersion:v newerThan:self.currentVersion]
        ? MGUpdateStatusAvailable : MGUpdateStatusUpToDate;
}

- (void)saveCache {
    NSDictionary *c = @{@"version": _latestVersion ?: @"",
                        @"tag": _latestTag ?: @"",
                        @"url": _downloadURL ?: @"",
                        @"at": @([NSDate timeIntervalSinceReferenceDate])};
    [[NSUserDefaults standardUserDefaults] setObject:c forKey:kMGUpdateCacheKey];
}

- (BOOL)checkedWithinLastDay {
    NSDictionary *c = [[NSUserDefaults standardUserDefaults] dictionaryForKey:kMGUpdateCacheKey];
    NSTimeInterval at = [c[@"at"] doubleValue];
    return at > 0 && ([NSDate timeIntervalSinceReferenceDate] - at) < 86400;
}

#pragma mark - 状态文案

- (BOOL)hasNewVersion { return _status == MGUpdateStatusAvailable; }

- (NSString *)buttonTitle {
    switch (_status) {
        case MGUpdateStatusChecking:  return @"检查中…";
        case MGUpdateStatusUpToDate:  return @"已是最新";
        case MGUpdateStatusAvailable: return @"查看新版本";
        case MGUpdateStatusFailed:    return @"重试检查";
        case MGUpdateStatusDownloading:
            return [NSString stringWithFormat:@"更新中 %.0f%%", _progress * 100];
        case MGUpdateStatusInstalling: return @"正在安装…";
        case MGUpdateStatusInstallFailed: return @"重试更新";
        case MGUpdateStatusIdle:
        default:                      return @"检查更新";
    }
}

- (NSString *)detailText {
    switch (_status) {
        case MGUpdateStatusChecking:
            return @"正在查询最新版本…";
        case MGUpdateStatusUpToDate:
            return [NSString stringWithFormat:@"当前 v%@，已经是最新版本", self.currentVersion];
        case MGUpdateStatusAvailable:
            return [NSString stringWithFormat:@"当前 v%@ · 最新 v%@，点右侧一键更新",
                    self.currentVersion, _latestVersion ?: @"—"];
        case MGUpdateStatusFailed:
            return @"这次没查成功，过一会儿再试";
        case MGUpdateStatusDownloading:
            return _updateNote.length ? _updateNote : @"正在抓更新包…";
        case MGUpdateStatusInstalling:
            return @"正在替换 App 并自动重启，不用管它";
        case MGUpdateStatusInstallFailed:
            return _updateNote.length ? _updateNote : @"更新没装成，可以再试一次";
        case MGUpdateStatusIdle:
        default:
            return [NSString stringWithFormat:@"当前 v%@", self.currentVersion];
    }
}

- (void)setStatus:(MGUpdateStatus)st {
    if (_status == st) return;
    _status = st;
    [self notifyChange];
}

- (void)notifyChange {
    if (!self.onChange) return;
    if ([NSThread isMainThread]) self.onChange();
    else dispatch_async(dispatch_get_main_queue(), self.onChange);
}

#pragma mark - 版本比较

+ (NSString *)normalize:(NSString *)v {
    NSString *s = [[v stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]] lowercaseString];
    if ([s hasPrefix:@"v"]) s = [s substringFromIndex:1];
    NSRange dash = [s rangeOfString:@"-"];           // 去掉 -beta / -rc 之类的尾巴
    if (dash.location != NSNotFound) s = [s substringToIndex:dash.location];
    return s;
}

/// 只接受「数字.数字(.数字...)」的稳定版版本号；预发布 / latest / 空串都返回 NO
+ (BOOL)isPlainVersionString:(NSString *)v {
    NSString *s = [v stringByTrimmingCharactersInSet:
                   [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!s.length) return NO;
    NSArray<NSString *> *parts = [s componentsSeparatedByString:@"."];
    if (parts.count < 2) return NO;
    NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
    for (NSString *part in parts) {
        if (!part.length) return NO;
        if ([part rangeOfCharacterFromSet:nonDigits].location != NSNotFound) return NO;
    }
    return YES;
}

/// tag 去掉可选的 v 前缀后必须是稳定版数字版本号；返回纯版本号（如 1.0.0）
+ (nullable NSString *)stableVersionFromTag:(NSString *)tag {
    NSString *s = [tag stringByTrimmingCharactersInSet:
                   [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([s hasPrefix:@"v"] || [s hasPrefix:@"V"]) s = [s substringFromIndex:1];
    if (![self isPlainVersionString:s]) return nil;
    return s;
}

/// 从 /baikaylyn/monitorgent/releases/tag/v0.19.0 里取最后一段当版本号
+ (nullable NSString *)versionFromReleasePath:(NSString *)path {
    NSString *last = path.lastPathComponent;
    if (!last.length) return nil;
    NSRange tag = [path rangeOfString:@"/releases/tag/"];
    if (tag.location == NSNotFound) return nil;
    return [self stableVersionFromTag:last];
}

+ (BOOL)isVersion:(NSString *)lhs newerThan:(NSString *)rhs {
    NSArray<NSString *> *a = [[self normalize:lhs] componentsSeparatedByString:@"."];
    NSArray<NSString *> *b = [[self normalize:rhs] componentsSeparatedByString:@"."];
    NSUInteger n = MAX(a.count, b.count);
    for (NSUInteger i = 0; i < n; i++) {
        NSInteger x = i < a.count ? a[i].integerValue : 0;
        NSInteger y = i < b.count ? b[i].integerValue : 0;
        if (x != y) return x > y;
    }
    return NO;
}

#pragma mark - JSON / HTML 解析

+ (NSDictionary<NSString *, NSString *> *)parseReleaseData:(NSData *)data {
    if (!data.length) return nil;
    NSDictionary *j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![j isKindOfClass:[NSDictionary class]]) return nil;
    NSString *tag = j[@"tag_name"];
    if (![tag isKindOfClass:[NSString class]] || !tag.length) return nil;
    NSString *version = [self stableVersionFromTag:tag];
    if (!version.length) return nil;                 // 预发布 / 异常 tag 不作为稳定更新推送
    if ([j[@"draft"] isKindOfClass:[NSNumber class]] && [j[@"draft"] boolValue]) return nil;
    if ([j[@"prerelease"] isKindOfClass:[NSNumber class]] && [j[@"prerelease"] boolValue]) return nil;

    // 优先挑与当前版本号严格匹配的 DMG 资产，其次任意 .dmg，最后退回 release 页面
    NSString *url = j[@"html_url"];
    NSString *best = nil, *fallback = nil;
    NSArray *assets = j[@"assets"];
    NSString *expected = [[NSString stringWithFormat:@"monitorgent-%@.dmg", version] lowercaseString];
    if ([assets isKindOfClass:[NSArray class]]) {
        for (NSDictionary *a in (NSArray *)assets) {
            if (![a isKindOfClass:[NSDictionary class]]) continue;
            NSString *name = a[@"name"], *dl = a[@"browser_download_url"];
            if (![name isKindOfClass:[NSString class]] || ![dl isKindOfClass:[NSString class]]) continue;
            if (![name.lowercaseString hasSuffix:@".dmg"]) continue;
            if (!fallback.length) fallback = dl;
            if ([name.lowercaseString isEqualToString:expected]) { best = dl; break; }
        }
    }
    if (best.length) url = best;
    else if (fallback.length) url = fallback;
    if (![url isKindOfClass:[NSString class]] || !url.length) return nil;
    return @{@"version": version, @"tag": tag, @"url": url};
}

/// 从 GitHub Release 页面 HTML 里找 DMG 资产直链（优先当前版本命名的那个）
+ (nullable NSString *)assetURLStringFromReleaseHTML:(NSData *)data version:(NSString *)version {
    if (!data.length || !version.length) return nil;
    NSString *html = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!html.length) return nil;
    NSRegularExpression *re = [NSRegularExpression
        regularExpressionWithPattern:@"href=\"([^\"]*/releases/download/[^\"]+\\.dmg(?:\\?[^\"]*)?)\""
                             options:NSRegularExpressionCaseInsensitive error:nil];
    if (!re) return nil;
    NSString *expected = [[NSString stringWithFormat:@"monitorgent-%@.dmg", version] lowercaseString];
    NSString *first = nil;
    for (NSTextCheckingResult *m in [re matchesInString:html options:0 range:NSMakeRange(0, html.length)]) {
        if (m.numberOfRanges < 2) continue;
        NSString *href = [html substringWithRange:[m rangeAtIndex:1]];
        href = [href stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"];
        if ([href hasPrefix:@"/"]) href = [@"https://github.com" stringByAppendingString:href];
        if (![href hasPrefix:@"https://"]) continue;
        if (!first) first = href;
        if ([href.lowercaseString containsString:expected]) return href;
    }
    return first;
}

/// jsDelivr 返回 {versions:[{version:"0.26.6"}, ...]}；只保留稳定数字 tag，返回最大版本及其原始 tag
+ (nullable NSDictionary<NSString *, NSString *> *)latestEntryFromJsdelivrData:(NSData *)data {
    if (!data.length) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:[NSDictionary class]]) return nil;
    id arr = ((NSDictionary *)obj)[@"versions"];
    if (![arr isKindOfClass:[NSArray class]]) return nil;
    NSString *bestVersion = nil, *bestTag = nil;
    for (id item in (NSArray *)arr) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        id raw = ((NSDictionary *)item)[@"version"];
        if (![raw isKindOfClass:[NSString class]]) continue;
        NSString *tag = [(NSString *)raw stringByTrimmingCharactersInSet:
                         [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *norm = [self stableVersionFromTag:tag];
        if (!norm.length) continue;
        if (!bestVersion || [self isVersion:norm newerThan:bestVersion]) {
            bestVersion = norm;
            bestTag = tag;
        }
    }
    if (!bestVersion || !bestTag.length) return nil;
    return @{@"version": bestVersion, @"tag": bestTag};
}

/// 更新包候选线路：实际资产直链 / 发版约定直链 → 各自直连 + 多个镜像（去重）
+ (NSArray<NSURL *> *)downloadCandidateURLsForPrimaryURL:(nullable NSString *)primaryURL
                                                     tag:(NSString *)tag
                                                 version:(NSString *)version {
    NSMutableArray<NSURL *> *bases = [NSMutableArray array];
    NSMutableSet<NSString *> *seenBase = [NSMutableSet set];
    void (^addBase)(NSURL *) = ^(NSURL *u) {
        if (!u) return;
        if (![u.scheme.lowercaseString isEqualToString:@"https"]) return;
        if (![u.path.lowercaseString hasSuffix:@".dmg"]) return;
        if ([seenBase containsObject:u.absoluteString]) return;
        [seenBase addObject:u.absoluteString];
        [bases addObject:u];
    };
    if (primaryURL.length) addBase([NSURL URLWithString:primaryURL]);
    addBase([self assetURLForTag:tag version:version]);

    NSMutableArray<NSURL *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    void (^addCand)(NSString *) = ^(NSString *s) {
        if (!s.length || [seen containsObject:s]) return;
        NSURL *u = [NSURL URLWithString:s];
        if (!u) return;
        [seen addObject:s];
        [out addObject:u];
    };
    for (NSURL *base in bases) {
        addCand(base.absoluteString);
        if (![base.host.lowercaseString isEqualToString:@"github.com"]) continue;
        for (NSString *prefix in MGDownloadMirrorPrefixes()) {
            addCand([prefix stringByAppendingString:base.absoluteString]);
        }
    }
    return out;
}

#pragma mark - 检查

- (void)checkIfDue {
    if ([self checkedWithinLastDay]) {
        // 有缓存就先把结论摆出来，不发请求
        [self notifyChange];
        return;
    }
    [self checkNow];
}

- (void)checkNow {
    if (_status == MGUpdateStatusChecking) return;
    _status = MGUpdateStatusChecking;
    _updateNote = nil;
    [self notifyChange];

    NSUInteger gen = ++_checkGen;
    _checkResolved = NO;
    __weak typeof(self) weakSelf = self;
    __block NSURLSessionDataTask *ghTask = nil;
    __block NSURLSessionDataTask *apiTask = nil;
    __block NSURLSessionDataTask *jdTask = nil;
    NSString *curVer = self.currentVersion;
    __block BOOL ghDone = NO, apiDone = NO, jdDone = NO;
    __block NSDictionary<NSString *, NSString *> *pendingJd = nil;
    __block void (^finish)(NSString *, NSString *, NSString *);
    __block void (^failIfAllDone)(void);

    // 三路并行：GitHub 网页跳转 / GitHub REST API / jsDelivr 版本列表。
    // 权威源（网页/API）任一返回即采信；jsDelivr 只报「已是最新」时给它 2 秒等待窗口，
    // 避免 jsDelivr 缓存落后把有更新的结果误判成已是最新；jsDelivr 报更新则直接采信。
    finish = ^(NSString *version, NSString *tag, NSString *assetURL) {
        dispatch_async(dispatch_get_main_queue(), ^{
            MGUpdate *s2 = weakSelf;
            if (!s2) return;
            if (gen != s2->_checkGen || s2->_checkResolved) return;
            NSString *v = [MGUpdate stableVersionFromTag:version ?: @""];
            if (!v.length) return;
            s2->_checkResolved = YES;
            [ghTask cancel];
            [apiTask cancel];
            [jdTask cancel];
            s2->_latestVersion = v;
            NSString *useTag = tag.length ? tag : [@"v" stringByAppendingString:v];
            s2->_latestTag = useTag;
            NSString *dl = assetURL;
            if (!dl.length) dl = [MGUpdate assetURLForTag:useTag version:v].absoluteString;
            s2->_downloadURL = dl.length ? dl : kMGReleaseLatestURL;
            s2->_status = [MGUpdate isVersion:v newerThan:s2.currentVersion]
                ? MGUpdateStatusAvailable : MGUpdateStatusUpToDate;
            [s2 saveCache];
            [s2 notifyChange];
        });
    };

    failIfAllDone = ^{
        MGUpdate *s2 = weakSelf;
        if (!s2) return;
        if (gen != s2->_checkGen || s2->_checkResolved) return;
        if (!(ghDone && apiDone && jdDone)) return;
        if (pendingJd) {
            finish(pendingJd[@"version"], pendingJd[@"tag"], nil);
            return;
        }
        s2->_checkResolved = YES;
        s2->_status = MGUpdateStatusFailed;
        [s2 notifyChange];
    };

    void (^markGhDone)(void) = ^{
        dispatch_async(dispatch_get_main_queue(), ^{ ghDone = YES; failIfAllDone(); });
    };
    void (^markApiDone)(void) = ^{
        dispatch_async(dispatch_get_main_queue(), ^{ apiDone = YES; failIfAllDone(); });
    };
    void (^markJdDone)(void) = ^{
        dispatch_async(dispatch_get_main_queue(), ^{ jdDone = YES; failIfAllDone(); });
    };

    // 源 1：GitHub /releases/latest 网页跳转到 /releases/tag/vX（不吃 API 配额）
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:
                                [NSURL URLWithString:kMGReleaseLatestURL]];
    req.timeoutInterval = 8;
    [req setValue:@"text/html,application/xhtml+xml" forHTTPHeaderField:@"Accept"];
    [req setValue:[NSString stringWithFormat:@"MonitorGent/%@", self.currentVersion]
        forHTTPHeaderField:@"User-Agent"];
    ghTask = [_session dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger code = [resp isKindOfClass:[NSHTTPURLResponse class]]
            ? [(NSHTTPURLResponse *)resp statusCode] : 0;
        if (!err && code == 200) {
            NSString *version = [MGUpdate versionFromReleasePath:resp.URL.path];
            if (version.length) {
                NSString *asset = [MGUpdate assetURLStringFromReleaseHTML:data version:version];
                finish(version, resp.URL.lastPathComponent, asset);
                return;
            }
        }
        markGhDone();
    }];
    [ghTask resume];

    // 源 2：GitHub REST API /releases/latest（可直接拿到真实资产 URL，但未登录有 60/h/IP 限流）
    NSMutableURLRequest *apiReq = [NSMutableURLRequest requestWithURL:
                                   [NSURL URLWithString:kMGReleaseApiURL]];
    apiReq.timeoutInterval = 8;
    [apiReq setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [apiReq setValue:@"2022-11-28" forHTTPHeaderField:@"X-GitHub-Api-Version"];
    [apiReq setValue:[NSString stringWithFormat:@"MonitorGent/%@", self.currentVersion]
   forHTTPHeaderField:@"User-Agent"];
    apiTask = [_session dataTaskWithRequest:apiReq
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger code = [resp isKindOfClass:[NSHTTPURLResponse class]]
            ? [(NSHTTPURLResponse *)resp statusCode] : 0;
        if (!err && code == 200) {
            NSDictionary<NSString *, NSString *> *rel = [MGUpdate parseReleaseData:data];
            if (rel[@"version"].length) {
                NSString *la = rel[@"url"];
                NSString *asset = ([la.lowercaseString hasSuffix:@".dmg"]
                                   && [la hasPrefix:@"https://"]) ? la : nil;
                finish(rel[@"version"], rel[@"tag"], asset);
                return;
            }
        }
        markApiDone();
    }];
    [apiTask resume];

    // 源 3：jsDelivr 的 GitHub tag 列表（国内一般可直连，但缓存可能滞后）
    NSMutableURLRequest *jdReq = [NSMutableURLRequest requestWithURL:
                                  [NSURL URLWithString:kMGJsdelivrVersionsURL]];
    jdReq.timeoutInterval = 10;
    [jdReq setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [jdReq setValue:[NSString stringWithFormat:@"MonitorGent/%@", self.currentVersion]
     forHTTPHeaderField:@"User-Agent"];
    jdTask = [_session dataTaskWithRequest:jdReq
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger code = [resp isKindOfClass:[NSHTTPURLResponse class]]
            ? [(NSHTTPURLResponse *)resp statusCode] : 0;
        if (!err && code == 200) {
            NSDictionary<NSString *, NSString *> *entry = [MGUpdate latestEntryFromJsdelivrData:data];
            if (entry[@"version"].length) {
                NSString *v = entry[@"version"];
                BOOL newer = [MGUpdate isVersion:v newerThan:curVer];
                if (newer) {
                    finish(v, entry[@"tag"], nil);
                    return;
                }
                // 只报「已是最新」：先等权威源 2 秒，避免 jsDelivr 缓存滞后。
                dispatch_async(dispatch_get_main_queue(), ^{
                    MGUpdate *s3 = weakSelf;
                    if (!s3 || gen != s3->_checkGen || s3->_checkResolved) return;
                    pendingJd = entry;
                    jdDone = YES;
                    failIfAllDone();
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                        MGUpdate *s2 = weakSelf;
                        if (!s2 || gen != s2->_checkGen || s2->_checkResolved) return;
                        if (pendingJd) finish(pendingJd[@"version"], pendingJd[@"tag"], nil);
                    });
                });
                return;
            }
        }
        markJdDone();
    }];
    [jdTask resume];
}

#pragma mark - 抓包与自更新

/// 发版约定：build/MonitorGent-<版本>.dmg 上传成资产，tag 形如 v0.19.0
+ (NSURL *)assetURLForTag:(NSString *)tag version:(NSString *)version {
    if (!tag.length || !version.length) return nil;
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@" /\\?#%"];
    if ([tag rangeOfCharacterFromSet:bad].location != NSNotFound) return nil;
    if ([version rangeOfCharacterFromSet:bad].location != NSNotFound) return nil;
    NSString *s = [NSString stringWithFormat:
        @"https://github.com/baikaylyn/monitorgent/releases/download/%@/MonitorGent-%@.dmg",
        tag, version];
    return [NSURL URLWithString:s];
}

static NSString *MGSizeText(long long bytes) {
    if (bytes >= 1048576) return [NSString stringWithFormat:@"%.1f MB", bytes / 1048576.0];
    if (bytes >= 1024) return [NSString stringWithFormat:@"%.0f KB", bytes / 1024.0];
    return [NSString stringWithFormat:@"%lld B", bytes];
}

- (NSString *)updateDir {
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                         NSUserDomainMask, YES).firstObject;
    NSString *dir = [base stringByAppendingPathComponent:@"MonitorGent/update"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                             withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

- (void)failWith:(NSString *)note {
    void (^b)(void) = ^{
        self->_status = MGUpdateStatusInstallFailed;
        self->_updateNote = note.length ? note : @"更新失败";
        [self notifyChange];
    };
    if ([NSThread isMainThread]) b();
    else dispatch_async(dispatch_get_main_queue(), b);
}

/// 跑一个命令行工具，返回退出码，stderr 拼到 *err
- (int)runTool:(NSString *)path args:(NSArray<NSString *> *)args error:(NSString **)err {
    NSTask *t = [[NSTask alloc] init];
    t.executableURL = [NSURL fileURLWithPath:path];
    t.arguments = args;
    NSPipe *pipe = [NSPipe pipe];
    t.standardError = pipe;
    t.standardOutput = [NSPipe pipe];
    NSError *e = nil;
    if (![t launchAndReturnError:&e]) {
        if (err) *err = e.localizedDescription ?: @"启动失败";
        return -1;
    }
    NSData *d = [pipe.fileHandleForReading readDataToEndOfFile];
    [t waitUntilExit];
    if (err) *err = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] ?: @"";
    return t.terminationStatus;
}

- (void)startUpdate {
    if (_status == MGUpdateStatusDownloading || _status == MGUpdateStatusInstalling) return;
    if (!_latestVersion.length) return;

    NSString *tag = _latestTag.length ? _latestTag : [@"v" stringByAppendingString:_latestVersion];
    NSArray<NSURL *> *cands = [MGUpdate downloadCandidateURLsForPrimaryURL:_downloadURL
                                                                       tag:tag
                                                                   version:_latestVersion];
    if (!cands.count) {
        [self failWith:@"更新包地址不合法"];
        return;
    }
    _downloadCandidates = cands;
    _downloadIndex = 0;
    _status = MGUpdateStatusDownloading;
    _progress = 0;
    _updateNote = @"正在连接…";
    _lastProgressNotify = 0;
    [self notifyChange];
    [self startDownloadCandidateAtIndex:0];
}

- (void)startDownloadCandidateAtIndex:(NSUInteger)idx {
    if (idx >= _downloadCandidates.count) return;
    NSURL *url = _downloadCandidates[idx];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.timeoutInterval = 20;              // 单次请求空闲超时，避免慢线路无限挂住
    [req setValue:[NSString stringWithFormat:@"MonitorGent/%@", self.currentVersion]
        forHTTPHeaderField:@"User-Agent"];
    [req setValue:@"application/octet-stream" forHTTPHeaderField:@"Accept"];

    if (!_dlSession) {
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForResource = 300;
        NSOperationQueue *q = [[NSOperationQueue alloc] init];
        q.maxConcurrentOperationCount = 1;
        _dlSession = [NSURLSession sessionWithConfiguration:cfg delegate:self delegateQueue:q];
    }
    [[_dlSession downloadTaskWithRequest:req] resume];
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
      didWriteData:(int64_t)bytesWritten
 totalBytesWritten:(int64_t)totalBytesWritten
totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    if (_status != MGUpdateStatusDownloading) return;
    if (totalBytesExpectedToWrite > 0) {
        _progress = (double)totalBytesWritten / (double)totalBytesExpectedToWrite;
        _updateNote = [NSString stringWithFormat:@"正在下载 %@ / %@",
                       MGSizeText(totalBytesWritten), MGSizeText(totalBytesExpectedToWrite)];
    } else {
        _updateNote = [NSString stringWithFormat:@"正在下载 %@", MGSizeText(totalBytesWritten)];
    }
    NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
    if (now - _lastProgressNotify < 0.25) return;   // 别把面板刷爆
    _lastProgressNotify = now;
    [self notifyChange];
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
didFinishDownloadingToURL:(NSURL *)location {
    if (_status != MGUpdateStatusDownloading) return;
    NSHTTPURLResponse *r = (NSHTTPURLResponse *)task.response;
    NSInteger code = [r isKindOfClass:[NSHTTPURLResponse class]] ? r.statusCode : 0;
    if (code != 200) {
        [self tryNextDownloadCandidateWithReason:[NSString stringWithFormat:@"HTTP %ld", (long)code]];
        return;
    }

    NSString *name = task.originalRequest.URL.lastPathComponent ?: @"MonitorGent-update.dmg";
    if (![name.lowercaseString hasSuffix:@".dmg"]) name = @"MonitorGent-update.dmg";
    NSString *dmg = [[self updateDir] stringByAppendingPathComponent:name];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:dmg error:nil];
    NSError *e = nil;
    if (![fm moveItemAtURL:location toURL:[NSURL fileURLWithPath:dmg] error:&e]) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self failWith:@"更新包落地失败"]; });
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ [self installFromDMG:dmg]; });
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    if (!error) return;
    if (_status != MGUpdateStatusDownloading) return;
    [self tryNextDownloadCandidateWithReason:error.localizedDescription ?: @"网络错误"];
}

/// 直连 / 当前镜像失败后，按候选队列换下一条线路（直连 → 多个镜像）
- (void)tryNextDownloadCandidateWithReason:(NSString *)reason {
    if (_status != MGUpdateStatusDownloading) return;
    _downloadIndex++;
    if (_downloadIndex < _downloadCandidates.count) {
        _progress = 0;
        _updateNote = [NSString stringWithFormat:@"当前线路不畅，切换备用线路（%lu/%lu）…",
                       (unsigned long)(_downloadIndex + 1), (unsigned long)_downloadCandidates.count];
        [self notifyChange];
        [self startDownloadCandidateAtIndex:_downloadIndex];
        return;
    }
    NSString *msg = reason.length ? [NSString stringWithFormat:@"下载失败：%@", reason] : @"下载失败";
    [self failWith:msg];
}

#pragma mark 解包 → 校验 → 替换

- (void)installFromDMG:(NSString *)dmg {
    NSString *target = [NSBundle mainBundle].bundlePath;
    if (!target.length) { [self failWith:@"不知道自己在哪，装不了"]; return; }
    if ([target containsString:@"AppTranslocation"]) {
        [self failWith:@"请先把 MonitorGent 拖到「应用程序」文件夹后再更新"];
        return;
    }
    NSString *parent = [target stringByDeletingLastPathComponent];
    if (![[NSFileManager defaultManager] isWritableFileAtPath:parent]) {
        [self failWith:@"当前账号没有写入 App 文件夹的权限，请用管理员账号或手动拖入更新"];
        return;
    }

    _status = MGUpdateStatusInstalling;
    _updateNote = @"正在解包更新包…";
    [self notifyChange];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *dir = [self updateDir];
        NSString *mnt = [dir stringByAppendingPathComponent:@"mnt"];
        [fm removeItemAtPath:mnt error:nil];
        [fm createDirectoryAtPath:mnt withIntermediateDirectories:YES attributes:nil error:nil];

        // 先校验 DMG 完整性，再挂载
        NSString *err = nil;
        int rc = [self runTool:@"/usr/bin/hdiutil" args:@[@"verify", dmg] error:&err];
        if (rc != 0) {
            [self failWith:@"更新包损坏（DMG 校验没通过）"];
            return;
        }
        err = nil;
        rc = [self runTool:@"/usr/bin/hdiutil"
                      args:@[@"attach", @"-nobrowse", @"-readonly", @"-mountpoint", mnt, dmg]
                     error:&err];
        if (rc != 0) {
            [self failWith:@"更新包挂载失败"];
            return;
        }

        NSString *srcApp = nil;
        for (NSString *n in [fm contentsOfDirectoryAtPath:mnt error:nil]) {
            if ([n hasSuffix:@".app"]) { srcApp = [mnt stringByAppendingPathComponent:n]; break; }
        }
        if (!srcApp) {
            [self runTool:@"/usr/bin/hdiutil" args:@[@"detach", mnt, @"-force"] error:NULL];
            [self failWith:@"更新包里没有 App"];
            return;
        }

        // 包里版本 / Bundle ID 必须与预期一致，否则不动本机
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
                              [srcApp stringByAppendingPathComponent:@"Contents/Info.plist"]];
        NSString *v = info[@"CFBundleShortVersionString"];
        NSString *bid = info[@"CFBundleIdentifier"];
        NSString *curBid = [NSBundle mainBundle].bundleIdentifier;
        if (![v isKindOfClass:[NSString class]] || ![v isEqualToString:self->_latestVersion]) {
            [self runTool:@"/usr/bin/hdiutil" args:@[@"detach", mnt, @"-force"] error:NULL];
            [self failWith:[NSString stringWithFormat:@"更新包版本不符（包里是 %@）", v ?: @"未知"]];
            return;
        }
        if (curBid.length && ![bid isEqualToString:curBid]) {
            [self runTool:@"/usr/bin/hdiutil" args:@[@"detach", mnt, @"-force"] error:NULL];
            [self failWith:@"更新包 App 标识不符"];
            return;
        }

        NSString *staged = [dir stringByAppendingPathComponent:@"staged/MonitorGent.app"];
        [fm removeItemAtPath:[dir stringByAppendingPathComponent:@"staged"] error:nil];
        [fm createDirectoryAtPath:[dir stringByAppendingPathComponent:@"staged"]
      withIntermediateDirectories:YES attributes:nil error:nil];
        err = nil;
        rc = [self runTool:@"/usr/bin/ditto" args:@[srcApp, staged] error:&err];
        [self runTool:@"/usr/bin/hdiutil" args:@[@"detach", mnt, @"-force"] error:NULL];
        if (rc != 0) {
            [self failWith:@"拷贝 App 失败"];
            return;
        }
        [self runTool:@"/usr/bin/xattr" args:@[@"-cr", staged] error:NULL];

        // 签名完整性校验：ad-hoc 或未来 Developer ID 签名都应通过
        err = nil;
        rc = [self runTool:@"/usr/bin/codesign"
                      args:@[@"--verify", @"--deep", @"--strict", staged] error:&err];
        if (rc != 0) {
            [self failWith:@"更新包签名校验没通过"];
            return;
        }

        // 交给独立脚本：等本进程退出 → 原子替换 → 拉起新版；失败则拉起旧版并记日志
        NSString *script = [dir stringByAppendingPathComponent:@"install.sh"];
        NSString *log = [dir stringByAppendingPathComponent:@"install.log"];
        NSString *pid = [NSString stringWithFormat:@"%d", getpid()];
        NSString *body = [NSString stringWithFormat:
            @"#!/bin/sh\n"
            @"exec >>%@ 2>&1\n"
            @"echo \"[$(/bin/date)] update start pid=%@\"\n"
            @"PID=%@\nTARGET=%@\nSRC=%@\nDMG=%@\n"
            @"reopen_old() {\n"
            @"  /usr/bin/open \"$TARGET\" >/dev/null 2>&1 || \"$TARGET/Contents/MacOS/MonitorGent\" >/dev/null 2>&1 &\n"
            @"}\n"
            @"i=0\n"
            @"while [ $i -lt 300 ]; do\n"
            @"  kill -0 \"$PID\" 2>/dev/null || break\n"
            @"  /bin/sleep 0.2; i=$((i+1))\n"
            @"done\n"
            @"if kill -0 \"$PID\" 2>/dev/null; then echo \"old process still alive\"; exit 1; fi\n"
            @"/bin/rm -rf \"$TARGET.new\"\n"
            @"if ! /usr/bin/ditto \"$SRC\" \"$TARGET.new\"; then\n"
            @"  echo \"ditto failed\"; /bin/rm -rf \"$TARGET.new\"; reopen_old; exit 1\n"
            @"fi\n"
            @"/usr/bin/xattr -cr \"$TARGET.new\" 2>/dev/null\n"
            @"/bin/rm -rf \"$TARGET.old\"\n"
            @"if ! /bin/mv \"$TARGET\" \"$TARGET.old\"; then\n"
            @"  echo \"move old failed\"; /bin/rm -rf \"$TARGET.new\"; reopen_old; exit 1\n"
            @"fi\n"
            @"if ! /bin/mv \"$TARGET.new\" \"$TARGET\"; then\n"
            @"  echo \"move new failed\"; /bin/mv \"$TARGET.old\" \"$TARGET\"; /bin/rm -rf \"$TARGET.new\"; reopen_old; exit 1\n"
            @"fi\n"
            @"/bin/rm -rf \"$TARGET.old\"\n"
            @"LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister\n"
            @"[ -x \"$LSREG\" ] && \"$LSREG\" -f \"$TARGET\" >/dev/null 2>&1\n"
            @"/bin/sleep 0.6\n"
            @"if ! /usr/bin/open \"$TARGET\"; then\n"
            @"  \"$TARGET/Contents/MacOS/MonitorGent\" >/dev/null 2>&1 &\n"
            @"fi\n"
            @"/bin/sleep 1\n"
            @"/bin/rm -rf \"$SRC\" \"$DMG\" \"$0\" 2>/dev/null\n"
            @"echo \"[$(/bin/date)] update done\"\n",
            MGShellQuote(log), pid, pid, MGShellQuote(target), MGShellQuote(staged), MGShellQuote(dmg)];
        NSError *we = nil;
        if (![body writeToFile:script atomically:YES encoding:NSUTF8StringEncoding error:&we]) {
            [self failWith:@"安装脚本写不进去"];
            return;
        }
        [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions: @(0755)}
                                         ofItemAtPath:script error:nil];

        NSTask *t = [[NSTask alloc] init];
        t.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
        t.arguments = @[script];
        if (![t launchAndReturnError:&we]) {
            [self failWith:@"安装脚本起不来"];
            return;
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            self->_updateNote = @"正在替换 App，马上重启…";
            [self notifyChange];
        });

        // 让脚本先跑起来，然后自己退出，由脚本完成替换并拉起新版
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.6 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [NSApp terminate:nil];
        });
    });
}

#pragma mark - 自检

+ (BOOL)runSelfTest {
    NSMutableString *log = [NSMutableString stringWithString:@"[更新检查]\n"];
    BOOL ok = YES;

    struct { const char *a, *b; BOOL want; } cases[] = {
        {"v0.19.0", "0.18.0", YES},
        {"0.18.1",  "0.18.0", YES},
        {"0.18.10", "0.18.9", YES},
        {"0.18.0",  "0.18.0", NO},
        {"0.18.0",  "0.19.0", NO},
        {"v1.0",    "0.99.9", YES},
        {"1.0.0",   "0.26.11", YES},
        {"0.26.11", "0.26.9", YES},
        {"0.26.10", "0.26.11", NO},
        {"0.18.0-beta", "0.18.0", NO},
    };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
        BOOL got = [self isVersion:[NSString stringWithUTF8String:cases[i].a]
                         newerThan:[NSString stringWithUTF8String:cases[i].b]];
        BOOL pass = (got == cases[i].want);
        if (!pass) ok = NO;
        [log appendFormat:@"  %@ %s > %s → %@（期望 %@）\n", pass ? @"✓" : @"✗",
                          cases[i].a, cases[i].b, got ? @"是" : @"否", cases[i].want ? @"是" : @"否"];
    }

    // 解析：带 DMG 资产 / 只有 html_url / 坏 JSON
    NSString *good = @"{\"tag_name\":\"v0.19.0\",\"html_url\":\"https://example.com/r\","
                     @"\"assets\":[{\"name\":\"notes.txt\",\"browser_download_url\":\"https://example.com/n.txt\"},"
                     @"{\"name\":\"MonitorGent-0.19.0.dmg\",\"browser_download_url\":\"https://example.com/a.dmg\"}]}";
    NSDictionary *p1 = [self parseReleaseData:[good dataUsingEncoding:NSUTF8StringEncoding]];
    BOOL p1ok = [p1[@"version"] isEqualToString:@"0.19.0"] &&
                [p1[@"tag"] isEqualToString:@"v0.19.0"] &&
                [p1[@"url"] isEqualToString:@"https://example.com/a.dmg"];
    if (!p1ok) ok = NO;
    [log appendFormat:@"  %@ 解析：版本 %@，链接指向 %@\n", p1ok ? @"✓" : @"✗",
                      p1[@"version"] ?: @"nil", p1[@"url"] ?: @"nil"];

    NSString *noAsset = @"{\"tag_name\":\"v0.20.0\",\"html_url\":\"https://example.com/r2\",\"assets\":[]}";
    NSDictionary *p2 = [self parseReleaseData:[noAsset dataUsingEncoding:NSUTF8StringEncoding]];
    BOOL p2ok = [p2[@"url"] isEqualToString:@"https://example.com/r2"];
    if (!p2ok) ok = NO;
    [log appendFormat:@"  %@ 无 DMG 资产时退回 release 页\n", p2ok ? @"✓" : @"✗"];

    BOOL p3ok = ([self parseReleaseData:[@"not json" dataUsingEncoding:NSUTF8StringEncoding]] == nil);
    if (!p3ok) ok = NO;
    [log appendFormat:@"  %@ 坏 JSON 返回 nil\n", p3ok ? @"✓" : @"✗"];

    NSString *pre = @"{\"tag_name\":\"v2.0.0-beta.1\",\"html_url\":\"https://example.com/pre\",\"assets\":[]}";
    BOOL preok = [self parseReleaseData:[pre dataUsingEncoding:NSUTF8StringEncoding]] == nil;
    if (!preok) ok = NO;
    [log appendFormat:@"  %@ 预发布 tag 不作为稳定更新推送\n", preok ? @"✓" : @"✗"];

    // 从 Release 页面 HTML 提取真实 DMG 资产直链（兼容资产名与约定不同 / 带签名参数）
    NSString *html = @"<a href=\"/baikaylyn/monitorgent/releases/download/v1.0.0/MonitorGent-1.0.0.dmg\">Download</a>";
    NSString *hu = [self assetURLStringFromReleaseHTML:[html dataUsingEncoding:NSUTF8StringEncoding]
                                               version:@"1.0.0"];
    BOOL htmlok = [hu isEqualToString:
        @"https://github.com/baikaylyn/monitorgent/releases/download/v1.0.0/MonitorGent-1.0.0.dmg"];
    if (!htmlok) ok = NO;
    [log appendFormat:@"  %@ HTML 资产链接 → %@\n", htmlok ? @"✓" : @"✗", hu ?: @"nil"];

    // jsDelivr 版本列表：过滤预发布/异常 tag，保留原始 tag（不一定带 v）
    NSString *jd = @"{\"versions\":[{\"version\":\"v0.26.9\"},{\"version\":\"0.26.10\"},"
                   @"{\"version\":\"latest\"},{\"version\":\"v1.0.0-beta\"}]}";
    NSDictionary *je = [self latestEntryFromJsdelivrData:[jd dataUsingEncoding:NSUTF8StringEncoding]];
    BOOL jdok = [je[@"version"] isEqualToString:@"0.26.10"] && [je[@"tag"] isEqualToString:@"0.26.10"];
    if (!jdok) ok = NO;
    [log appendFormat:@"  %@ jsDelivr 取最大稳定 tag 并保留原始写法（%@ / %@）\n",
                      jdok ? @"✓" : @"✗", je[@"version"] ?: @"nil", je[@"tag"] ?: @"nil"];

    // 跳转路径解析
    struct { const char *path; const char *want; } paths[] = {
        {"/baikaylyn/monitorgent/releases/tag/v0.19.0", "0.19.0"},
        {"/baikaylyn/monitorgent/releases/tag/0.20.1", "0.20.1"},
        {"/baikaylyn/monitorgent/releases", ""},
        {"/baikaylyn/monitorgent/releases/tag/latest", ""},
        {"/baikaylyn/monitorgent/releases/tag/v1.0.0-beta", ""},
    };
    for (size_t i = 0; i < sizeof(paths) / sizeof(paths[0]); i++) {
        NSString *got = [self versionFromReleasePath:[NSString stringWithUTF8String:paths[i].path]] ?: @"";
        NSString *want = [NSString stringWithUTF8String:paths[i].want];
        BOOL pass = [got isEqualToString:want];
        if (!pass) ok = NO;
        [log appendFormat:@"  %@ 路径 ...%s → “%@”\n", pass ? @"✓" : @"✗",
                          strrchr(paths[i].path, '/') ?: paths[i].path, got];
    }

    // 发布资产地址（按发版约定拼）
    NSURL *a1 = [self assetURLForTag:@"v0.20.0" version:@"0.20.0"];
    BOOL a1ok = [a1.absoluteString isEqualToString:
                 @"https://github.com/baikaylyn/monitorgent/releases/download/v0.20.0/MonitorGent-0.20.0.dmg"];
    if (!a1ok) ok = NO;
    [log appendFormat:@"  %@ 资产地址 %@\n", a1ok ? @"✓" : @"✗", a1.absoluteString ?: @"nil"];

    BOOL a2ok = ([self assetURLForTag:@"" version:@"1.0"] == nil) &&
                ([self assetURLForTag:@"v1.0" version:@""] == nil) &&
                ([self assetURLForTag:@"v1.0/x" version:@"1.0"] == nil);
    if (!a2ok) ok = NO;
    [log appendFormat:@"  %@ 空 tag / 空版本 / 含斜杠都拒绝\n", a2ok ? @"✓" : @"✗"];

    // 下载候选：直连 + 镜像队列；Release 页面（非 .dmg）不会被当成资产
    NSString *canon = @"https://github.com/baikaylyn/monitorgent/releases/download/v1.0.0/MonitorGent-1.0.0.dmg";
    NSArray<NSURL *> *c1 = [self downloadCandidateURLsForPrimaryURL:canon tag:@"v1.0.0" version:@"1.0.0"];
    BOOL c1ok = c1.count == 4 && [c1[0].absoluteString isEqualToString:canon] &&
                [c1[1].absoluteString isEqualToString:[@"https://gh-proxy.com/" stringByAppendingString:canon]];
    if (!c1ok) ok = NO;
    [log appendFormat:@"  %@ 下载候选直连 + 3 镜像去重（%lu 条）\n", c1ok ? @"✓" : @"✗", (unsigned long)c1.count];

    NSArray<NSURL *> *c2 = [self downloadCandidateURLsForPrimaryURL:
        @"https://github.com/baikaylyn/monitorgent/releases/tag/v1.0.0" tag:@"v1.0.0" version:@"1.0.0"];
    BOOL c2ok = c2.count == 4 && [c2[0].absoluteString isEqualToString:canon];
    if (!c2ok) ok = NO;
    [log appendFormat:@"  %@ 非 DMG 的 primary 回退到发版约定直链\n", c2ok ? @"✓" : @"✗"];

    NSString *quoted = MGShellQuote(@"/Applications/My 'App'/MonitorGent.app");
    NSString *wantQuoted = @"'/Applications/My '\\''App'\\''/MonitorGent.app'";
    BOOL qok = [quoted isEqualToString:wantQuoted];
    if (!qok) ok = NO;
    [log appendFormat:@"  %@ 安装脚本路径安全转义（%@）\n", qok ? @"✓" : @"✗", quoted];

    // 文案不能泄漏来源
    MGUpdate *u = [MGUpdate shared];
    BOOL clean = YES;
    for (NSString *t in @[u.buttonTitle, u.detailText]) {
        NSString *low = t.lowercaseString;
        if ([low containsString:@"github"] || [low containsString:@"baikaylyn"] ||
            [low containsString:@"http"]) clean = NO;
    }
    if (!clean) ok = NO;
    [log appendFormat:@"  %@ 按钮/文案不含仓库信息（“%@” / “%@”）\n",
                      clean ? @"✓" : @"✗", u.buttonTitle, u.detailText];

    printf("%s", log.UTF8String);
    printf("%s\n", ok ? "[更新检查] 自检通过" : "[更新检查] 自检失败");
    return ok;
}

@end