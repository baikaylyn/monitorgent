//
//  MGUpdate.m
//  MonitorGent
//

#import "MGUpdate.h"
#import <AppKit/AppKit.h>
#import <CommonCrypto/CommonDigest.h>

// 不用 api.github.com：未登录的 API 是按出口 IP 算 60 次/小时的，家宽、公司网、公共 WiFi
// 很容易被人先把额度用完（实测本机直接 403 rate limited）。
// /releases/latest 是普通网页跳转，不受这个限制，落到 /releases/tag/vX 就能拿到版本号。
static NSString *const kMGReleaseLatestURL = @"https://github.com/baikaylyn/monitorgent/releases/latest";
// 国内网络直连 github.com 经常超时，用它兜底查最新 tag（jsDelivr 的 GitHub 数据接口，国内可直连）
static NSString *const kMGJsdelivrVersionsURL = @"https://data.jsdelivr.com/v1/packages/gh/baikaylyn/monitorgent";
// GitHub REST API：不依赖 github.com 网页跳转，但未登录按出口 IP 限 60 次/小时，
// 因此只作为三路并行源之一；403/限流不影响另外两路。
static NSString *const kMGReleaseApiURL = @"https://api.github.com/repos/baikaylyn/monitorgent/releases/latest";
// 仓库内更新清单：版本 + DMG 文件名 + SHA-256。CDN / raw / 加速镜像三路，
// 即使 GitHub Release 页面或 API 被限流、缓存滞后，也能拿到权威版本与校验值。
static NSString *const kMGManifestRawURL = @"https://raw.githubusercontent.com/baikaylyn/monitorgent/main/updates/latest.json";
static NSString *const kMGManifestCDNURL = @"https://cdn.jsdelivr.net/gh/baikaylyn/monitorgent@main/updates/latest.json";
static NSString *const kMGManifestProxyURL = @"https://gh-proxy.com/https://raw.githubusercontent.com/baikaylyn/monitorgent/main/updates/latest.json";
// 更新包直连失败时依次尝试的镜像（必须支持 /https://github.com/... 前缀形式）
static NSArray<NSString *> *MGDownloadMirrorPrefixes(void) {
    return @[@"https://gh-proxy.com/", @"https://ghfast.top/", @"https://ghproxy.net/"];
}
static NSString *const kMGUpdateCacheKey = @"MGUpdateCache";     // {version, tag, url, at}

@interface MGUpdate () <NSURLSessionDownloadDelegate, NSURLSessionDelegate>
+ (BOOL)isPlainVersionString:(NSString *)v;
+ (nullable NSString *)stableVersionFromTag:(NSString *)tag;
+ (NSString *)releaseTagForTag:(NSString *)tag version:(NSString *)version;
+ (nullable NSDictionary<NSString *, NSString *> *)latestEntryFromJsdelivrData:(NSData *)data;
+ (nullable NSString *)assetURLStringFromReleaseHTML:(NSData *)data version:(NSString *)version;
+ (nullable NSDictionary<NSString *, id> *)parseManifestData:(NSData *)data;
+ (nullable NSString *)sha256OfFileAtPath:(NSString *)path;
+ (nullable NSString *)assetURLStringForTag:(NSString *)tag dmgName:(NSString *)dmg;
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
    NSString *_downloadURL;       // release 资产直链（缓存用，UI 不显示）
    NSString *_latestSHA256;      // 更新清单给出的 DMG SHA-256；没有则仅做签名/结构校验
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
    NSString *v = c[@"version"], *u = c[@"url"], *tag = c[@"tag"], *sha = c[@"sha256"];
    if (!v.length) return;
    _latestVersion = v;
    _latestTag = [MGUpdate releaseTagForTag:tag ?: @"" version:v];
    _downloadURL = u;
    // 兼容旧缓存：旧版可能把 jsDelivr 的裸 tag（如 1.0.5）连同 404 地址写进缓存，
    // 读取时归一化 tag 并重建正确的 v 前缀资产地址。
    NSString *barePrefix = [_latestTag hasPrefix:@"v"] ? [_latestTag substringFromIndex:1] : @"";
    if ((tag.length && ![tag isEqualToString:_latestTag]) ||
        (barePrefix.length && _downloadURL.length &&
         [_downloadURL rangeOfString:[NSString stringWithFormat:@"/releases/download/%@/", barePrefix]].location != NSNotFound)) {
        NSURL *canon = [MGUpdate assetURLForTag:_latestTag version:v];
        if (canon) _downloadURL = canon.absoluteString;
    }
    _latestSHA256 = [sha isKindOfClass:[NSString class]] ? sha : nil;
    _status = [MGUpdate isVersion:v newerThan:self.currentVersion]
        ? MGUpdateStatusAvailable : MGUpdateStatusUpToDate;
}

- (void)saveCache {
    NSDictionary *c = @{@"version": _latestVersion ?: @"",
                        @"tag": _latestTag ?: @"",
                        @"url": _downloadURL ?: @"",
                        @"sha256": _latestSHA256 ?: @"",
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

/// 本仓库的 Release tag 约定是 v<版本号>。jsDelivr 版本列表会返回裸版本号
/// （如 1.0.5），GitHub Release 下载路径必须用 v1.0.5，否则 404。
/// 这里统一把「裸稳定版本号」归一化为 v 前缀；其它自定义 tag 原样保留。
+ (NSString *)releaseTagForTag:(NSString *)tag version:(NSString *)version {
    NSString *t = [tag stringByTrimmingCharactersInSet:
                   [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *v = [self stableVersionFromTag:version ?: @""] ?: @"";
    if (!t.length) return v.length ? [@"v" stringByAppendingString:v] : @"";
    if (![t hasPrefix:@"v"] && ![t hasPrefix:@"V"]) {
        NSString *tv = [self stableVersionFromTag:t];
        if (tv.length && (!v.length || [tv isEqualToString:v])) {
            return [@"v" stringByAppendingString:t];
        }
    }
    return t;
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

/// jsDelivr 返回 {versions:[{version:"0.26.6"}, ...]}；只保留稳定数字 tag，
/// 返回最大版本并把裸版本号归一化为仓库约定的 v 前缀 tag。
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
            bestTag = [self releaseTagForTag:tag version:norm];
        }
    }
    if (!bestVersion || !bestTag.length) return nil;
    return @{@"version": bestVersion, @"tag": bestTag};
}

/// 更新清单：{version, tag, dmg, sha256}。只接受稳定版本、纯文件名、64 位十六进制 SHA-256。
+ (nullable NSDictionary<NSString *, id> *)parseManifestData:(NSData *)data {
    if (!data.length) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:[NSDictionary class]]) return nil;
    NSDictionary *j = (NSDictionary *)obj;
    NSString *rawVersion = [j[@"version"] isKindOfClass:[NSString class]] ? j[@"version"] : @"";
    NSString *version = [self stableVersionFromTag:rawVersion];
    if (!version.length) return nil;
    NSString *rawTag = [j[@"tag"] isKindOfClass:[NSString class]] ? j[@"tag"] : @"";
    NSString *tag = rawTag.length ? [self releaseTagForTag:rawTag version:version]
                                  : [@"v" stringByAppendingString:version];
    NSString *tagVersion = [self stableVersionFromTag:tag];
    if (!tagVersion.length || ![tagVersion isEqualToString:version]) return nil;
    NSString *dmg = [j[@"dmg"] isKindOfClass:[NSString class]] ? j[@"dmg"] : @"";
    if (![dmg.lowercaseString hasSuffix:@".dmg"] || dmg.length > 128) return nil;
    if ([dmg containsString:@"/"] || [dmg containsString:@"\\"] ||
        [dmg containsString:@".."] || [dmg rangeOfCharacterFromSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) return nil;
    NSString *sha = [j[@"sha256"] isKindOfClass:[NSString class]] ? [j[@"sha256"] lowercaseString] : @"";
    if (sha.length != 64) return nil;
    NSCharacterSet *nonHex = [[NSCharacterSet characterSetWithCharactersInString:
                               @"0123456789abcdef"] invertedSet];
    if ([sha rangeOfCharacterFromSet:nonHex].location != NSNotFound) return nil;
    NSMutableDictionary *out = [@{@"version": version, @"tag": tag, @"dmg": dmg, @"sha256": sha} mutableCopy];
    if ([j[@"size"] isKindOfClass:[NSNumber class]]) out[@"size"] = j[@"size"];
    return out;
}

+ (nullable NSString *)sha256OfFileAtPath:(NSString *)path {
    if (!path.length) return nil;
    NSData *d = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    if (!d) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(d.bytes, (CC_LONG)d.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [hex appendFormat:@"%02x", digest[i]];
    return hex.copy;
}

/// 按清单里的 DMG 文件名拼 Release 资产直链（仅允许 github.com 的 release 路径）
+ (nullable NSString *)assetURLStringForTag:(NSString *)tag dmgName:(NSString *)dmg {
    if (!tag.length || !dmg.length) return nil;
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@" /\\?#%"];
    if ([tag rangeOfCharacterFromSet:bad].location != NSNotFound) return nil;
    if ([dmg rangeOfCharacterFromSet:bad].location != NSNotFound) return nil;
    if (![dmg.lowercaseString hasSuffix:@".dmg"]) return nil;
    return [NSString stringWithFormat:
        @"https://github.com/baikaylyn/monitorgent/releases/download/%@/%@", tag, dmg];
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
    // 无论上层给的是 jsDelivr 的裸版本号还是带 v 的 tag，都拼成真实 Release 路径
    NSString *normTag = [self releaseTagForTag:tag version:version];
    if (primaryURL.length) {
        BOOL wrongBareTag = ![[tag stringByTrimmingCharactersInSet:
                               [NSCharacterSet whitespaceAndNewlineCharacterSet]]
                              isEqualToString:normTag] &&
            [primaryURL rangeOfString:[NSString stringWithFormat:@"/releases/download/%@/",
                                       [tag stringByTrimmingCharactersInSet:
                                        [NSCharacterSet whitespaceAndNewlineCharacterSet]]]].location != NSNotFound;
        if (!wrongBareTag) addBase([NSURL URLWithString:primaryURL]);
    }
    addBase([self assetURLForTag:normTag version:version]);

    NSMutableArray<NSURL *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    void (^addCand)(NSString *) = ^(NSString *s) {
        if (!s.length || [seen containsObject:s]) return;
        NSURL *u = [NSURL URLWithString:s];
        if (!u) return;
        [seen addObject:s];
        [out addObject:u];
    };
    // 国内网络直连 GitHub 资产常限速到几十 KB/s，但不断流；镜像能跑满带宽。
    // 因此 github.com 资产先走镜像（gh-proxy 优先），再回退直连；有 SHA-256 兜底不会装错包。
    for (NSURL *base in bases) {
        if ([base.host.lowercaseString isEqualToString:@"github.com"]) {
            for (NSString *prefix in MGDownloadMirrorPrefixes()) {
                addCand([prefix stringByAppendingString:base.absoluteString]);
            }
        }
        addCand(base.absoluteString);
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
    __block NSMutableArray<NSURLSessionDataTask *> *tasks = [NSMutableArray array];
    NSString *curVer = self.currentVersion;
    __block NSInteger remaining = 6;   // 网页 / API / jsDelivr / 清单 raw / 清单 CDN / 清单镜像
    __block BOOL upToDateScheduled = NO;
    __block NSArray<NSString *> *pendingUpToDate = nil;
    __block void (^apply)(NSString *, NSString *, NSString *, NSString *);
    __block void (^finish)(NSString *, NSString *, NSString *, NSString *);
    __block void (^sourceDone)(void);

    void (^cancelTasks)(void) = ^{
        for (NSURLSessionDataTask *t in tasks) [t cancel];
    };

    apply = ^(NSString *version, NSString *tag, NSString *assetURL, NSString *sha256) {
        MGUpdate *s2 = weakSelf;
        if (!s2 || gen != s2->_checkGen) return;
        NSString *v = [MGUpdate stableVersionFromTag:version ?: @""];
        if (!v.length) return;
        s2->_latestVersion = v;
        NSString *useTag = [MGUpdate releaseTagForTag:tag ?: @"" version:v];
        s2->_latestTag = useTag;
        NSString *dl = assetURL;
        if (!dl.length) dl = [MGUpdate assetURLForTag:useTag version:v].absoluteString;
        s2->_downloadURL = dl.length ? dl : kMGReleaseLatestURL;
        s2->_latestSHA256 = sha256.length == 64 ? sha256.lowercaseString : nil;
        s2->_status = [MGUpdate isVersion:v newerThan:s2.currentVersion]
            ? MGUpdateStatusAvailable : MGUpdateStatusUpToDate;
        [s2 saveCache];
        [s2 notifyChange];
    };

    // 权威源任一返回「有新版」立即采信；返回「已是最新」时留 1.8 秒窗口，
    // 等清单 / 其它源确认没有刚发布的新版本，避免缓存滞后把新版本说成最新。
    finish = ^(NSString *version, NSString *tag, NSString *assetURL, NSString *sha256) {
        dispatch_async(dispatch_get_main_queue(), ^{
            MGUpdate *s2 = weakSelf;
            if (!s2 || gen != s2->_checkGen || s2->_checkResolved) return;
            NSString *v = [MGUpdate stableVersionFromTag:version ?: @""];
            if (!v.length) return;
            if ([MGUpdate isVersion:v newerThan:curVer]) {
                s2->_checkResolved = YES;
                cancelTasks();
                apply(v, tag, assetURL, sha256);
                return;
            }
            if (upToDateScheduled) return;
            upToDateScheduled = YES;
            pendingUpToDate = @[v, tag ?: @"", assetURL ?: @"", sha256 ?: @""];
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.8 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                MGUpdate *s3 = weakSelf;
                if (!s3 || gen != s3->_checkGen || s3->_checkResolved) return;
                s3->_checkResolved = YES;
                cancelTasks();
                apply(pendingUpToDate[0], pendingUpToDate[1], pendingUpToDate[2], pendingUpToDate[3]);
            });
        });
    };

    sourceDone = ^{
        dispatch_async(dispatch_get_main_queue(), ^{
            MGUpdate *s2 = weakSelf;
            if (!s2 || gen != s2->_checkGen) return;
            if (remaining > 0) remaining--;
            if (remaining > 0 || s2->_checkResolved) return;
            if (pendingUpToDate) {
                s2->_checkResolved = YES;
                cancelTasks();
                apply(pendingUpToDate[0], pendingUpToDate[1], pendingUpToDate[2], pendingUpToDate[3]);
                return;
            }
            s2->_checkResolved = YES;
            s2->_status = MGUpdateStatusFailed;
            [s2 notifyChange];
        });
    };

    NSString *ua = [NSString stringWithFormat:@"MonitorGent/%@", self.currentVersion];

    // 源 1：GitHub /releases/latest 网页跳转到 /releases/tag/vX（不吃 API 配额）
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:
                                [NSURL URLWithString:kMGReleaseLatestURL]];
    req.timeoutInterval = 8;
    [req setValue:@"text/html,application/xhtml+xml" forHTTPHeaderField:@"Accept"];
    [req setValue:ua forHTTPHeaderField:@"User-Agent"];
    NSURLSessionDataTask *ghTask = [_session dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger code = [resp isKindOfClass:[NSHTTPURLResponse class]]
            ? [(NSHTTPURLResponse *)resp statusCode] : 0;
        if (!err && code == 200) {
            NSString *version = [MGUpdate versionFromReleasePath:resp.URL.path];
            if (version.length) {
                NSString *asset = [MGUpdate assetURLStringFromReleaseHTML:data version:version];
                finish(version, resp.URL.lastPathComponent, asset, nil);
            }
        }
        sourceDone();
    }];
    [tasks addObject:ghTask];
    [ghTask resume];

    // 源 2：GitHub REST API /releases/latest（可直接拿到真实资产 URL，但未登录有 60/h/IP 限流）
    NSMutableURLRequest *apiReq = [NSMutableURLRequest requestWithURL:
                                   [NSURL URLWithString:kMGReleaseApiURL]];
    apiReq.timeoutInterval = 8;
    [apiReq setValue:@"application/vnd.github+json" forHTTPHeaderField:@"Accept"];
    [apiReq setValue:@"2022-11-28" forHTTPHeaderField:@"X-GitHub-Api-Version"];
    [apiReq setValue:ua forHTTPHeaderField:@"User-Agent"];
    NSURLSessionDataTask *apiTask = [_session dataTaskWithRequest:apiReq
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger code = [resp isKindOfClass:[NSHTTPURLResponse class]]
            ? [(NSHTTPURLResponse *)resp statusCode] : 0;
        if (!err && code == 200) {
            NSDictionary<NSString *, NSString *> *rel = [MGUpdate parseReleaseData:data];
            if (rel[@"version"].length) {
                NSString *la = rel[@"url"];
                NSString *asset = ([la.lowercaseString hasSuffix:@".dmg"]
                                   && [la hasPrefix:@"https://"]) ? la : nil;
                finish(rel[@"version"], rel[@"tag"], asset, nil);
            }
        }
        sourceDone();
    }];
    [tasks addObject:apiTask];
    [apiTask resume];

    // 源 3：jsDelivr 的 GitHub tag 列表（国内一般可直连，但缓存可能滞后）
    NSMutableURLRequest *jdReq = [NSMutableURLRequest requestWithURL:
                                  [NSURL URLWithString:kMGJsdelivrVersionsURL]];
    jdReq.timeoutInterval = 10;
    [jdReq setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [jdReq setValue:ua forHTTPHeaderField:@"User-Agent"];
    NSURLSessionDataTask *jdTask = [_session dataTaskWithRequest:jdReq
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger code = [resp isKindOfClass:[NSHTTPURLResponse class]]
            ? [(NSHTTPURLResponse *)resp statusCode] : 0;
        if (!err && code == 200) {
            NSDictionary<NSString *, NSString *> *entry = [MGUpdate latestEntryFromJsdelivrData:data];
            if (entry[@"version"].length) {
                finish(entry[@"version"], entry[@"tag"], nil, nil);
            }
        }
        sourceDone();
    }];
    [tasks addObject:jdTask];
    [jdTask resume];

    // 源 4-6：仓库更新清单（raw / jsDelivr CDN / 镜像），带版本、资产名与 SHA-256
    for (NSString *urlStr in @[kMGManifestRawURL, kMGManifestCDNURL, kMGManifestProxyURL]) {
        NSMutableURLRequest *mReq = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
        mReq.timeoutInterval = 8;
        [mReq setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        [mReq setValue:ua forHTTPHeaderField:@"User-Agent"];
        NSURLSessionDataTask *mTask = [_session dataTaskWithRequest:mReq
            completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            NSInteger code = [resp isKindOfClass:[NSHTTPURLResponse class]]
                ? [(NSHTTPURLResponse *)resp statusCode] : 0;
            if (!err && code == 200) {
                NSDictionary<NSString *, id> *m = [MGUpdate parseManifestData:data];
                if (m) {
                    NSString *asset = [MGUpdate assetURLStringForTag:m[@"tag"] dmgName:m[@"dmg"]];
                    finish(m[@"version"], m[@"tag"], asset, m[@"sha256"]);
                }
            }
            sourceDone();
        }];
        [tasks addObject:mTask];
        [mTask resume];
    }
}

#pragma mark - 抓包与自更新

/// 发版约定：build/MonitorGent-<版本>.dmg 上传成资产，tag 形如 v0.19.0
+ (NSURL *)assetURLForTag:(NSString *)tag version:(NSString *)version {
    if (!tag.length || !version.length) return nil;
    NSString *normTag = [self releaseTagForTag:tag version:version];
    if (!normTag.length) return nil;
    NSCharacterSet *bad = [NSCharacterSet characterSetWithCharactersInString:@" /\\?#%"];
    if ([normTag rangeOfCharacterFromSet:bad].location != NSNotFound) return nil;
    if ([version rangeOfCharacterFromSet:bad].location != NSNotFound) return nil;
    NSString *s = [NSString stringWithFormat:
        @"https://github.com/baikaylyn/monitorgent/releases/download/%@/MonitorGent-%@.dmg",
        normTag, version];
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

- (nullable NSString *)runToolOutput:(NSString *)path args:(NSArray<NSString *> *)args {
    NSTask *t = [[NSTask alloc] init];
    t.executableURL = [NSURL fileURLWithPath:path];
    t.arguments = args;
    NSPipe *out = [NSPipe pipe];
    t.standardOutput = out;
    t.standardError = [NSPipe pipe];
    NSError *e = nil;
    if (![t launchAndReturnError:&e]) return nil;
    NSData *d = [out.fileHandleForReading readDataToEndOfFile];
    [t waitUntilExit];
    if (t.terminationStatus != 0) return nil;
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
}

- (nullable NSString *)teamIdentifierForApp:(NSString *)appPath {
    NSString *out = nil;
    [self runTool:@"/usr/bin/codesign" args:@[@"-dv", @"--verbose=2", appPath] error:&out];
    for (NSString *line in [out componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        if ([line hasPrefix:@"TeamIdentifier="]) {
            return [[line substringFromIndex:@"TeamIdentifier=".length]
                    stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        }
    }
    return nil;
}

/// 按 tag 拉取仓库清单（CDN / raw / 网页 raw / 镜像），用于补齐 SHA-256；
/// 拿不到不阻塞更新，只是退回签名+结构校验。
- (void)fetchManifestForTag:(NSString *)tag completion:(void (^)(NSDictionary<NSString *, id> * _Nullable manifest))completion {
    if (![MGUpdate stableVersionFromTag:tag].length) { completion(nil); return; }
    NSArray<NSString *> *urls = @[
        [NSString stringWithFormat:@"https://cdn.jsdelivr.net/gh/baikaylyn/monitorgent@%@/updates/latest.json", tag],
        [NSString stringWithFormat:@"https://raw.githubusercontent.com/baikaylyn/monitorgent/%@/updates/latest.json", tag],
        [NSString stringWithFormat:@"https://github.com/baikaylyn/monitorgent/raw/%@/updates/latest.json", tag],
        [NSString stringWithFormat:@"https://gh-proxy.com/https://raw.githubusercontent.com/baikaylyn/monitorgent/%@/updates/latest.json", tag],
    ];
    __block BOOL finished = NO;
    __block NSInteger left = (NSInteger)urls.count;
    NSString *ua = [NSString stringWithFormat:@"MonitorGent/%@", self.currentVersion];
    for (NSString *urlStr in urls) {
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:urlStr]];
        req.timeoutInterval = 4;
        [req setValue:@"application/json" forHTTPHeaderField:@"Accept"];
        [req setValue:ua forHTTPHeaderField:@"User-Agent"];
        NSURLSessionDataTask *t = [_session dataTaskWithRequest:req
            completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            NSInteger code = [resp isKindOfClass:[NSHTTPURLResponse class]]
                ? [(NSHTTPURLResponse *)resp statusCode] : 0;
            NSDictionary<NSString *, id> *m = nil;
            if (!err && code == 200) m = [MGUpdate parseManifestData:data];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (finished) return;
                if (m) {
                    finished = YES;
                    completion(m);
                    return;
                }
                left--;
                if (left <= 0) {
                    finished = YES;
                    completion(nil);
                }
            });
        }];
        [t resume];
    }
}

- (void)startUpdate {
    if (_status == MGUpdateStatusDownloading || _status == MGUpdateStatusInstalling) return;
    if (!_latestVersion.length) return;
    if (_latestSHA256.length) { [self beginUpdateDownload]; return; }

    NSString *tag = [MGUpdate releaseTagForTag:_latestTag ?: @"" version:_latestVersion ?: @""];
    _status = MGUpdateStatusDownloading;
    _progress = 0;
    _updateNote = @"正在确认更新信息…";
    [self notifyChange];
    __weak typeof(self) weakSelf = self;
    [self fetchManifestForTag:tag completion:^(NSDictionary<NSString *, id> *m) {
        MGUpdate *s2 = weakSelf;
        if (!s2 || s2->_status != MGUpdateStatusDownloading) return;
        if (m && [m[@"version"] isEqualToString:s2->_latestVersion] &&
            [m[@"sha256"] isKindOfClass:[NSString class]] && [m[@"sha256"] length] == 64) {
            s2->_latestSHA256 = [m[@"sha256"] lowercaseString];
            [s2 saveCache];
        }
        [s2 beginUpdateDownload];
    }];
}

- (void)beginUpdateDownload {
    NSString *tag = [MGUpdate releaseTagForTag:_latestTag ?: @"" version:_latestVersion ?: @""];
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
    if (_latestSHA256.length) {
        NSString *actual = [MGUpdate sha256OfFileAtPath:dmg];
        if (![actual.lowercaseString isEqualToString:_latestSHA256.lowercaseString]) {
            [fm removeItemAtPath:dmg error:nil];
            [self tryNextDownloadCandidateWithReason:@"更新包校验不一致，已切换线路"];
            return;
        }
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

    NSString *expectedSHA = _latestSHA256.lowercaseString;
    NSString *expectedVersion = _latestVersion;

    _status = MGUpdateStatusInstalling;
    _updateNote = @"正在解包更新包…";
    [self notifyChange];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *dir = [self updateDir];
        NSString *mnt = [dir stringByAppendingPathComponent:@"mnt"];
        [fm removeItemAtPath:mnt error:nil];
        [fm createDirectoryAtPath:mnt withIntermediateDirectories:YES attributes:nil error:nil];

        // 清单带 SHA-256 时，先在本地再算一遍，和下载完成时做双重校验
        if (expectedSHA.length) {
            NSString *got = [[MGUpdate sha256OfFileAtPath:dmg] lowercaseString];
            if (![got isEqualToString:expectedSHA]) {
                [self failWith:@"更新包校验不一致，已停止安装"];
                return;
            }
        }
        // 再校验 DMG 完整性并挂载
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
        if (![v isKindOfClass:[NSString class]] || ![v isEqualToString:expectedVersion]) {
            [self runTool:@"/usr/bin/hdiutil" args:@[@"detach", mnt, @"-force"] error:NULL];
            [self failWith:[NSString stringWithFormat:@"更新包版本不符（包里是 %@）", v ?: @"未知"]];
            return;
        }
        if (curBid.length && ![bid isEqualToString:curBid]) {
            [self runTool:@"/usr/bin/hdiutil" args:@[@"detach", mnt, @"-force"] error:NULL];
            [self failWith:@"更新包 App 标识不符"];
            return;
        }
        // 可执行文件必须位于 bundle 内、是普通文件、且包含当前 Mac 可运行的架构
        NSString *execName = info[@"CFBundleExecutable"];
        if (![execName isKindOfClass:[NSString class]] || !execName.length ||
            [execName containsString:@"/"] || [execName isEqualToString:@"."] ||
            [execName isEqualToString:@".."]) {
            [self runTool:@"/usr/bin/hdiutil" args:@[@"detach", mnt, @"-force"] error:NULL];
            [self failWith:@"更新包可执行文件路径无效"];
            return;
        }
        NSString *execPath = [[srcApp stringByAppendingPathComponent:@"Contents/MacOS"]
                              stringByAppendingPathComponent:execName];
        BOOL execIsDir = NO;
        if (![fm fileExistsAtPath:execPath isDirectory:&execIsDir] || execIsDir) {
            [self runTool:@"/usr/bin/hdiutil" args:@[@"detach", mnt, @"-force"] error:NULL];
            [self failWith:@"更新包缺少可执行文件"];
            return;
        }
        NSString *archText = [self runToolOutput:@"/usr/bin/lipo" args:@[@"-archs", execPath]];
        NSArray<NSString *> *archs = archText.length
            ? [archText componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
            : @[];
#if defined(__arm64__)
        BOOL archOK = [archs containsObject:@"arm64"] || [archs containsObject:@"x86_64"];
#else
        BOOL archOK = [archs containsObject:@"x86_64"];
#endif
        if (!archOK) {
            [self runTool:@"/usr/bin/hdiutil" args:@[@"detach", mnt, @"-force"] error:NULL];
            [self failWith:@"更新包架构与当前 Mac 不匹配"];
            return;
        }
        // 当前应用有真实 Developer ID 团队时，更新包必须是同一团队签名
        NSString *curTeam = [self teamIdentifierForApp:[NSBundle mainBundle].bundlePath];
        NSString *newTeam = [self teamIdentifierForApp:srcApp];
        if (curTeam.length && ![curTeam isEqualToString:@"not set"] &&
            ![curTeam isEqualToString:newTeam]) {
            [self runTool:@"/usr/bin/hdiutil" args:@[@"detach", mnt, @"-force"] error:NULL];
            [self failWith:@"更新包签名团队与当前应用不一致"];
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

    // jsDelivr 版本列表：过滤预发布/异常 tag，并把裸版本号归一化为 v 前缀 tag
    NSString *jd = @"{\"versions\":[{\"version\":\"v0.26.9\"},{\"version\":\"0.26.10\"},"
                   @"{\"version\":\"latest\"},{\"version\":\"v1.0.0-beta\"}]}";
    NSDictionary *je = [self latestEntryFromJsdelivrData:[jd dataUsingEncoding:NSUTF8StringEncoding]];
    BOOL jdok = [je[@"version"] isEqualToString:@"0.26.10"] && [je[@"tag"] isEqualToString:@"v0.26.10"];
    if (!jdok) ok = NO;
    [log appendFormat:@"  %@ jsDelivr 取最大稳定版本并归一化 v 前缀 tag（%@ / %@）\n",
                      jdok ? @"✓" : @"✗", je[@"version"] ?: @"nil", je[@"tag"] ?: @"nil"];

    // 回归：裸版本号 tag 也必须拼到真实 Release 路径，不能拼成 /download/1.0.5/
    BOOL t1 = [[self releaseTagForTag:@"1.0.5" version:@"1.0.5"] isEqualToString:@"v1.0.5"] &&
              [[self releaseTagForTag:@"v1.0.5" version:@"1.0.5"] isEqualToString:@"v1.0.5"] &&
              [[self releaseTagForTag:@"" version:@"1.0.5"] isEqualToString:@"v1.0.5"];
    NSURL *aBare = [self assetURLForTag:@"1.0.5" version:@"1.0.5"];
    BOOL t1b = [aBare.absoluteString isEqualToString:
        @"https://github.com/baikaylyn/monitorgent/releases/download/v1.0.5/MonitorGent-1.0.5.dmg"];
    if (!t1 || !t1b) ok = NO;
    [log appendFormat:@"  %@ 裸 tag 归一化并拼出 v 前缀资产地址（%@）\n",
                      (t1 && t1b) ? @"✓" : @"✗", aBare.absoluteString ?: @"nil"];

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
    BOOL c1ok = c1.count == 4 &&
                [c1[0].absoluteString isEqualToString:[@"https://gh-proxy.com/" stringByAppendingString:canon]] &&
                [c1[3].absoluteString isEqualToString:canon];
    if (!c1ok) ok = NO;
    [log appendFormat:@"  %@ 下载候选 3 镜像优先 + 直连兜底去重（%lu 条）\n", c1ok ? @"✓" : @"✗", (unsigned long)c1.count];

    NSArray<NSURL *> *c2 = [self downloadCandidateURLsForPrimaryURL:
        @"https://github.com/baikaylyn/monitorgent/releases/tag/v1.0.0" tag:@"v1.0.0" version:@"1.0.0"];
    BOOL c2ok = c2.count == 4 && [c2[3].absoluteString isEqualToString:canon];
    if (!c2ok) ok = NO;
    [log appendFormat:@"  %@ 非 DMG 的 primary 回退到镜像优先候选\n", c2ok ? @"✓" : @"✗"];

    // 回归：旧缓存里的裸 tag 404 地址应被丢弃，候选全部走 v 前缀真实资产
    NSString *bareBad = @"https://github.com/baikaylyn/monitorgent/releases/download/1.0.5/MonitorGent-1.0.5.dmg";
    NSString *canon105 = @"https://github.com/baikaylyn/monitorgent/releases/download/v1.0.5/MonitorGent-1.0.5.dmg";
    NSArray<NSURL *> *c3 = [self downloadCandidateURLsForPrimaryURL:bareBad tag:@"1.0.5" version:@"1.0.5"];
    BOOL c3ok = c3.count == 4 &&
                [c3[0].absoluteString isEqualToString:[@"https://gh-proxy.com/" stringByAppendingString:canon105]] &&
                [c3[3].absoluteString isEqualToString:canon105];
    if (!c3ok) ok = NO;
    [log appendFormat:@"  %@ 旧裸 tag 404 地址被替换为 v 前缀候选（%lu 条）\n",
                      c3ok ? @"✓" : @"✗", (unsigned long)c3.count];

    // 更新清单：合法清单解析；非法 SHA / 路径穿越 / 缺失项全部拒绝
    NSString *manifestJSON = @"{\"version\":\"1.0.1\",\"tag\":\"v1.0.1\","
        @"\"dmg\":\"MonitorGent-1.0.1.dmg\",\"sha256\":\"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"}";
    NSDictionary *mf = [self parseManifestData:[manifestJSON dataUsingEncoding:NSUTF8StringEncoding]];
    BOOL mfok = [mf[@"version"] isEqualToString:@"1.0.1"] &&
                [mf[@"tag"] isEqualToString:@"v1.0.1"] &&
                [mf[@"dmg"] isEqualToString:@"MonitorGent-1.0.1.dmg"] &&
                [mf[@"sha256"] length] == 64;
    if (!mfok) ok = NO;
    [log appendFormat:@"  %@ 更新清单：版本 %@ / 资产 %@ / SHA %@…\n", mfok ? @"✓" : @"✗",
                      mf[@"version"] ?: @"nil", mf[@"dmg"] ?: @"nil",
                      [mf[@"sha256"] length] >= 8 ? [mf[@"sha256"] substringToIndex:8] : @"nil"];

    NSString *bareManifestJSON = @"{\"version\":\"1.0.2\",\"tag\":\"1.0.2\","
        @"\"dmg\":\"MonitorGent-1.0.2.dmg\",\"sha256\":\"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"}";
    NSDictionary *mfb = [self parseManifestData:[bareManifestJSON dataUsingEncoding:NSUTF8StringEncoding]];
    BOOL mfbareOk = [mfb[@"tag"] isEqualToString:@"v1.0.2"];
    if (!mfbareOk) ok = NO;
    [log appendFormat:@"  %@ 清单裸 tag 归一化为 v 前缀（%@）\n", mfbareOk ? @"✓" : @"✗", mfb[@"tag"] ?: @"nil"];

    NSString *badManifest = @"{\"version\":\"1.0.1\",\"tag\":\"v1.0.1\","
        @"\"dmg\":\"../evil.dmg\",\"sha256\":\"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\"}";
    BOOL mfbad1 = [self parseManifestData:[badManifest dataUsingEncoding:NSUTF8StringEncoding]] == nil;
    NSString *badSHA = @"{\"version\":\"1.0.1\",\"tag\":\"v1.0.1\","
        @"\"dmg\":\"MonitorGent-1.0.1.dmg\",\"sha256\":\"xyz\"}";
    BOOL mfbad2 = [self parseManifestData:[badSHA dataUsingEncoding:NSUTF8StringEncoding]] == nil;
    if (!(mfbad1 && mfbad2)) ok = NO;
    [log appendFormat:@"  %@ 更新清单拒绝非法路径与非法 SHA\n", (mfbad1 && mfbad2) ? @"✓" : @"✗"];

    NSString *shaTmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"mg-sha-selftest.txt"];
    [[@"abc" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:shaTmp atomically:YES];
    NSString *shaGot = [self sha256OfFileAtPath:shaTmp];
    [[NSFileManager defaultManager] removeItemAtPath:shaTmp error:nil];
    BOOL shaok = [shaGot isEqualToString:
        @"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"];
    if (!shaok) ok = NO;
    [log appendFormat:@"  %@ 文件 SHA-256 计算（abc → %@）\n", shaok ? @"✓" : @"✗", shaGot ?: @"nil"];

    NSString *mAsset = [self assetURLStringForTag:@"v1.0.1" dmgName:@"MonitorGent-1.0.1.dmg"];
    BOOL maok = [mAsset isEqualToString:
        @"https://github.com/baikaylyn/monitorgent/releases/download/v1.0.1/MonitorGent-1.0.1.dmg"] &&
        [self assetURLStringForTag:@"v1.0.1" dmgName:@"../evil.dmg"] == nil;
    if (!maok) ok = NO;
    [log appendFormat:@"  %@ 清单资产名拼直链并拒绝路径穿越\n", maok ? @"✓" : @"✗"];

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