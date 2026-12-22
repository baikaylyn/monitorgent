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
// 更新包直连失败时再走一次镜像
static NSString *const kMGDownloadMirrorPrefix = @"https://gh-proxy.com/";
static NSString *const kMGUpdateCacheKey = @"MGUpdateCache";     // {version, url, at}

@interface MGUpdate () <NSURLSessionDownloadDelegate, NSURLSessionDelegate>
@end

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
    BOOL _usedMirror;                // 当前下载是否已切到镜像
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

#pragma mark - 备用版本源（jsDelivr）

/// jsDelivr 返回 {versions:[{version:"0.26.6"}, ...]}，取出最大的版本号
+ (nullable NSString *)latestVersionFromJsdelivrData:(NSData *)data {
    if (!data.length) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if (![obj isKindOfClass:[NSDictionary class]]) return nil;
    id arr = ((NSDictionary *)obj)[@"versions"];
    if (![arr isKindOfClass:[NSArray class]]) return nil;
    NSString *best = nil;
    for (id item in (NSArray *)arr) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        id v = ((NSDictionary *)item)[@"version"];
        if (![v isKindOfClass:[NSString class]]) continue;
        NSString *norm = [self normalize:v];
        if (!norm.length) continue;
        if (!best || [self isVersion:norm newerThan:best]) best = norm;
    }
    return best;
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

    NSUInteger gen = ++_checkGen;
    _checkResolved = NO;
    __weak typeof(self) weakSelf = self;
    __block NSURLSessionDataTask *ghTask = nil;
    __block NSURLSessionDataTask *jdTask = nil;

    // 两个源并行查：谁先返回有效版本号就用谁，另一个直接取消。
    // GitHub 直连在国内经常超时；jsDelivr 走国内可访问的 CDN 数据接口兜底。
    void (^resolve)(NSString *, NSString *, BOOL) = ^(NSString *version, NSString *tag, BOOL fromJsdelivr) {
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen != self2->_checkGen || self2->_checkResolved) return;
            NSString *v = [MGUpdate normalize:version ?: @""];
            if (!v.length) return;
            self2->_checkResolved = YES;
            [ghTask cancel];
            [jdTask cancel];
            self2->_latestVersion = v;
            self2->_latestTag = tag.length ? tag : [@"v" stringByAppendingString:v];
            NSURL *asset = [MGUpdate assetURLForTag:self2->_latestTag version:v];
            // jsDelivr 只能读代码/标签，下载地址仍按发版约定拼（下载失败时还会自动切镜像）
            self2->_downloadURL = asset.absoluteString ?: kMGReleaseLatestURL;
            self2->_status = [MGUpdate isVersion:v newerThan:self2.currentVersion]
                ? MGUpdateStatusAvailable : MGUpdateStatusUpToDate;
            [self2 saveCache];
            [self2 notifyChange];
        });
    };
    void (^failIfPending)(void) = ^{
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen != self2->_checkGen || self2->_checkResolved) return;
            self2->_checkResolved = YES;
            [ghTask cancel];
            [jdTask cancel];
            self2->_status = MGUpdateStatusFailed;
            [self2 notifyChange];
        });
    };

    // 源 1：GitHub /releases/latest 跳转到 /releases/tag/vX
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:
                                [NSURL URLWithString:kMGReleaseLatestURL]];
    req.timeoutInterval = 8;
    [req setValue:@"text/html" forHTTPHeaderField:@"Accept"];
    [req setValue:[NSString stringWithFormat:@"MonitorGent/%@", self.currentVersion]
        forHTTPHeaderField:@"User-Agent"];
    ghTask = [_session dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSURL *finalURL = resp.URL;
        NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
        if (!err && code == 200) {
            NSString *version = [MGUpdate versionFromReleasePath:finalURL.path];
            if (version.length) {
                resolve(version, finalURL.lastPathComponent, NO);
                return;
            }
        }
        // GitHub 失败不直接判死：等 jsDelivr 的结果；若 jsDelivr 也已失败才收尾
        __strong typeof(weakSelf) self2 = weakSelf;
        if (!self2) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen != self2->_checkGen || self2->_checkResolved || !jdTask) return;
            // jdTask 还在跑就让 jsDelivr 决定；它失败/超时会调 failIfPending
        });
        if (jdTask.state == NSURLSessionTaskStateCompleted) failIfPending();
    }];
    [ghTask resume];

    // 源 2：jsDelivr 的 GitHub 版本列表
    NSMutableURLRequest *jdReq = [NSMutableURLRequest requestWithURL:
                                  [NSURL URLWithString:kMGJsdelivrVersionsURL]];
    jdReq.timeoutInterval = 10;
    [jdReq setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [jdReq setValue:[NSString stringWithFormat:@"MonitorGent/%@", self.currentVersion]
     forHTTPHeaderField:@"User-Agent"];
    jdTask = [_session dataTaskWithRequest:jdReq
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger code = [(NSHTTPURLResponse *)resp statusCode];
        if (!err && code == 200) {
            NSString *v = [MGUpdate latestVersionFromJsdelivrData:data];
            if (v.length) {
                resolve(v, [@"v" stringByAppendingString:v], YES);
                return;
            }
        }
        failIfPending();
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
    _status = MGUpdateStatusInstallFailed;
    _updateNote = note;
    [self notifyChange];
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

    NSURL *asset = [MGUpdate assetURLForTag:_latestTag ?: [@"v" stringByAppendingString:_latestVersion]
                                    version:_latestVersion];
    if (!asset) {
        [self failWith:@"更新包地址不合法"];
        return;
    }

    _usedMirror = NO;
    _status = MGUpdateStatusDownloading;
    _progress = 0;
    _updateNote = @"正在连接…";
    _lastProgressNotify = 0;
    [self notifyChange];

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:asset];
    req.timeoutInterval = 60;
    [req setValue:[NSString stringWithFormat:@"MonitorGent/%@", self.currentVersion]
        forHTTPHeaderField:@"User-Agent"];

    if (!_dlSession) {
        NSOperationQueue *q = [[NSOperationQueue alloc] init];
        q.maxConcurrentOperationCount = 1;
        _dlSession = [NSURLSession sessionWithConfiguration:
                      [NSURLSessionConfiguration ephemeralSessionConfiguration]
                                                 delegate:self delegateQueue:q];
    }
    [[_dlSession downloadTaskWithRequest:req] resume];
}

- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task
      didWriteData:(int64_t)bytesWritten
 totalBytesWritten:(int64_t)totalBytesWritten
totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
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
    NSHTTPURLResponse *r = (NSHTTPURLResponse *)task.response;
    NSInteger code = [r isKindOfClass:[NSHTTPURLResponse class]] ? r.statusCode : 0;
    if (code != 200) {
        if (!_usedMirror) { [self retryDownloadViaMirror]; return; }
        [self failWith:[NSString stringWithFormat:@"更新包没拿到（HTTP %ld）", (long)code]];
        return;
    }

    NSString *dmg = [[self updateDir] stringByAppendingPathComponent:
                     task.originalRequest.URL.lastPathComponent ?: @"MonitorGent-update.dmg"];
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm removeItemAtPath:dmg error:nil];
    NSError *e = nil;
    if (![fm moveItemAtURL:location toURL:[NSURL fileURLWithPath:dmg] error:&e]) {
        [self failWith:@"更新包落地失败"];
        return;
    }
    [self installFromDMG:dmg];
}

- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    if (!error) return;
    if (_status != MGUpdateStatusDownloading) return;
    if (!_usedMirror) { [self retryDownloadViaMirror]; return; }
    [self failWith:[NSString stringWithFormat:@"下载中断：%@", error.localizedDescription ?: @"网络错误"]];
}

/// 直连 GitHub 失败时切到镜像再下一次（只重试一次）
- (void)retryDownloadViaMirror {
    if (_usedMirror || !_latestVersion.length) return;
    NSURL *asset = [MGUpdate assetURLForTag:_latestTag ?: [@"v" stringByAppendingString:_latestVersion]
                                    version:_latestVersion];
    if (!asset) return;
    _usedMirror = YES;
    _progress = 0;
    _updateNote = @"直连不畅，切换备用线路…";
    [self notifyChange];
    NSURL *mirror = [NSURL URLWithString:[kMGDownloadMirrorPrefix stringByAppendingString:asset.absoluteString]];
    if (!mirror) { [self failWith:@"下载线路不可用"]; return; }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:mirror];
    req.timeoutInterval = 90;
    [req setValue:[NSString stringWithFormat:@"MonitorGent/%@", self.currentVersion]
        forHTTPHeaderField:@"User-Agent"];
    [[_dlSession downloadTaskWithRequest:req] resume];
}

#pragma mark 解包 → 校验 → 替换

- (void)installFromDMG:(NSString *)dmg {
    _status = MGUpdateStatusInstalling;
    _updateNote = @"正在解包更新包…";
    [self notifyChange];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSString *dir = [self updateDir];
        NSString *mnt = [dir stringByAppendingPathComponent:@"mnt"];
        [fm removeItemAtPath:mnt error:nil];
        [fm createDirectoryAtPath:mnt withIntermediateDirectories:YES attributes:nil error:nil];

        NSString *err = nil;
        int rc = [self runTool:@"/usr/bin/hdiutil"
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

        // 包里版本必须正好是要装的那个版本，否则不动本机
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
                              [srcApp stringByAppendingPathComponent:@"Contents/Info.plist"]];
        NSString *v = info[@"CFBundleShortVersionString"];
        if (![v isEqualToString:self->_latestVersion]) {
            [self runTool:@"/usr/bin/hdiutil" args:@[@"detach", mnt, @"-force"] error:NULL];
            [self failWith:[NSString stringWithFormat:@"更新包版本不符（包里是 %@）", v ?: @"未知"]];
            return;
        }

        NSString *staged = [dir stringByAppendingPathComponent:@"staged/MonitorGent.app"];
        [fm removeItemAtPath:[dir stringByAppendingPathComponent:@"staged"] error:nil];
        [fm createDirectoryAtPath:[dir stringByAppendingPathComponent:@"staged"]
      withIntermediateDirectories:YES attributes:nil error:nil];
        rc = [self runTool:@"/usr/bin/ditto" args:@[srcApp, staged] error:&err];
        [self runTool:@"/usr/bin/hdiutil" args:@[@"detach", mnt, @"-force"] error:NULL];
        if (rc != 0) {
            [self failWith:@"拷贝 App 失败"];
            return;
        }
        [self runTool:@"/usr/bin/xattr" args:@[@"-cr", staged] error:NULL];

        // 交给一个独立脚本：等本进程退出 → 换目录 → 拉起新版
        NSString *target = [NSBundle mainBundle].bundlePath;
        if (!target.length) { [self failWith:@"不知道自己在哪，装不了"]; return; }

        NSString *script = [dir stringByAppendingPathComponent:@"install.sh"];
        NSString *body = [NSString stringWithFormat:
            @"#!/bin/sh\n"
            @"TARGET='%@'\nSRC='%@'\n"
            @"i=0\n"
            @"while [ $i -lt 200 ]; do\n"
            @"  /usr/bin/pgrep -x MonitorGent >/dev/null 2>&1 || break\n"
            @"  sleep 0.2; i=$((i+1))\n"
            @"done\n"
            @"/bin/rm -rf \"$TARGET.new\"\n"
            @"/usr/bin/ditto \"$SRC\" \"$TARGET.new\" || exit 1\n"
            @"/usr/bin/xattr -cr \"$TARGET.new\" 2>/dev/null\n"
            @"/bin/rm -rf \"$TARGET.old\"\n"
            @"/bin/mv \"$TARGET\" \"$TARGET.old\" || { /bin/rm -rf \"$TARGET.new\"; exit 1; }\n"
            @"/bin/mv \"$TARGET.new\" \"$TARGET\" || { /bin/mv \"$TARGET.old\" \"$TARGET\"; exit 1; }\n"
            @"/bin/rm -rf \"$TARGET.old\"\n"
            @"LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister\n"
            @"[ -x \"$LSREG\" ] && \"$LSREG\" -f \"$TARGET\" >/dev/null 2>&1\n"
            @"sleep 0.6\n"
            @"if ! /usr/bin/open -a \"$TARGET\"; then\n"
            @"  \"$TARGET/Contents/MacOS/MonitorGent\" >/dev/null 2>&1 &\n"
            @"fi\n"
            @"sleep 1\n"
            @"/bin/rm -rf \"$SRC\" \"%@\" 2>/dev/null\n",
            target, staged, dmg];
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

        self->_updateNote = @"正在替换 App，马上重启…";
        [self notifyChange];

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