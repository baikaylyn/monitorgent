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
static NSString *const kMGUpdateCacheKey = @"MGUpdateCache";     // {version, url, at}

@implementation MGUpdate {
    MGUpdateStatus _status;
    NSString *_latestVersion;
    NSString *_downloadURL;
    NSURLSession *_session;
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
    NSString *v = c[@"version"], *u = c[@"url"];
    if (!v.length) return;
    _latestVersion = v;
    _downloadURL = u;
    _status = [MGUpdate isVersion:v newerThan:self.currentVersion]
        ? MGUpdateStatusAvailable : MGUpdateStatusUpToDate;
}

- (void)saveCache {
    NSDictionary *c = @{@"version": _latestVersion ?: @"",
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
            return [NSString stringWithFormat:@"当前 v%@ · 最新 v%@，点右侧按钮下载",
                    self.currentVersion, _latestVersion ?: @"—"];
        case MGUpdateStatusFailed:
            return @"这次没查成功，过一会儿再试";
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

/// 从 /baikaylyn/monitorgent/releases/tag/v0.19.0 里取最后一段当版本号
+ (nullable NSString *)versionFromReleasePath:(NSString *)path {
    NSString *last = path.lastPathComponent;
    if (!last.length) return nil;
    NSRange tag = [path rangeOfString:@"/releases/tag/"];
    if (tag.location == NSNotFound) return nil;
    NSString *v = [self normalize:last];
    if (!v.length) return nil;
    // 只接受「数字.数字」这种形状，防止拿到 latest 之类的字样
    NSCharacterSet *digits = [NSCharacterSet characterSetWithCharactersInString:@"0123456789."];
    if ([[v stringByTrimmingCharactersInSet:digits] length] > 0) return nil;
    return v;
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

#pragma mark - JSON 解析

+ (NSDictionary<NSString *, NSString *> *)parseReleaseData:(NSData *)data {
    if (!data.length) return nil;
    NSDictionary *j = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![j isKindOfClass:[NSDictionary class]]) return nil;
    NSString *tag = j[@"tag_name"];
    if (![tag isKindOfClass:[NSString class]] || !tag.length) return nil;

    // 优先挑 DMG 资产，没有就退回 release 页面
    NSString *url = j[@"html_url"];
    NSArray *assets = j[@"assets"];
    if ([assets isKindOfClass:[NSArray class]]) {
        for (NSDictionary *a in assets) {
            if (![a isKindOfClass:[NSDictionary class]]) continue;
            NSString *name = a[@"name"], *dl = a[@"browser_download_url"];
            if ([name isKindOfClass:[NSString class]] && [dl isKindOfClass:[NSString class]] &&
                [name.lowercaseString hasSuffix:@".dmg"]) {
                url = dl;
                break;
            }
        }
    }
    if (![url isKindOfClass:[NSString class]] || !url.length) return nil;
    return @{@"version": [self normalize:tag], @"url": url};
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
    [self notifyChange];

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:
                                [NSURL URLWithString:kMGReleaseLatestURL]];
    req.timeoutInterval = 12;
    [req setValue:@"text/html" forHTTPHeaderField:@"Accept"];
    [req setValue:[NSString stringWithFormat:@"MonitorGent/%@", self.currentVersion]
        forHTTPHeaderField:@"User-Agent"];

    __weak typeof(self) weakSelf = self;
    NSURLSessionDataTask *task = [_session dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;

        // 跟着跳转走到 /releases/tag/vX，版本号就是路径最后一段
        NSString *version = nil;
        NSURL *finalURL = resp.URL;
        NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
        if (!err && code == 200) {
            version = [MGUpdate versionFromReleasePath:finalURL.path];
        }

        dispatch_async(dispatch_get_main_queue(), ^{
            if (!version.length) {
                self2->_status = MGUpdateStatusFailed;
                [self2 notifyChange];
                return;
            }
            self2->_latestVersion = version;
            self2->_downloadURL = finalURL.absoluteString;
            self2->_status = [MGUpdate isVersion:version newerThan:self2.currentVersion]
                ? MGUpdateStatusAvailable : MGUpdateStatusUpToDate;
            [self2 saveCache];
            [self2 notifyChange];
        });
    }];
    [task resume];
}

- (void)openDownloadPage {
    if (_status != MGUpdateStatusAvailable || !_downloadURL.length) return;
    NSURL *u = [NSURL URLWithString:_downloadURL];
    if (u) [[NSWorkspace sharedWorkspace] openURL:u];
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

    // 跳转路径解析
    struct { const char *path; const char *want; } paths[] = {
        {"/baikaylyn/monitorgent/releases/tag/v0.19.0", "0.19.0"},
        {"/baikaylyn/monitorgent/releases/tag/0.20.1", "0.20.1"},
        {"/baikaylyn/monitorgent/releases", ""},
        {"/baikaylyn/monitorgent/releases/tag/latest", ""},
    };
    for (size_t i = 0; i < sizeof(paths) / sizeof(paths[0]); i++) {
        NSString *got = [self versionFromReleasePath:[NSString stringWithUTF8String:paths[i].path]] ?: @"";
        NSString *want = [NSString stringWithUTF8String:paths[i].want];
        BOOL pass = [got isEqualToString:want];
        if (!pass) ok = NO;
        [log appendFormat:@"  %@ 路径 ...%s → “%@”\n", pass ? @"✓" : @"✗",
                          strrchr(paths[i].path, '/') ?: paths[i].path, got];
    }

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