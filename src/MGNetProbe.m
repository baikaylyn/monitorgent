//
//  MGNetProbe.m
//  MonitorGent
//

#import "MGNetProbe.h"
#import <CoreWLAN/CoreWLAN.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <netinet/ip.h>
#include <netinet/ip_icmp.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>
#include <math.h>

static NSString *const kMGCachedIPKey = @"MGPublicIP";
static NSString *const kMGCachedIPDateKey = @"MGPublicIPDate";
static NSString *const kMGCachedCountryKey = @"MGPublicIPCountry";

@implementation MGNetInfo
- (instancetype)init {
    self = [super init];
    if (self) {
        _pingMs = NAN;
        _pingLatestMs = NAN;
        _pingHost = @"223.5.5.5";
        _pingLoss = 0;
    }
    return self;
}
@end

#pragma mark - ICMP

static uint16_t MGChecksum(void *data, int len) {
    uint32_t sum = 0;
    uint16_t *p = (uint16_t *)data;
    while (len > 1) { sum += *p++; len -= 2; }
    if (len == 1) sum += *(uint8_t *)p;
    while (sum >> 16) sum = (sum & 0xffff) + (sum >> 16);
    return (uint16_t)(~sum);
}

static double MGPingOnce(const char *host, int timeoutMs, uint16_t seq) {
    int fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_ICMP);
    if (fd < 0) return NAN;

    struct timeval tv = {timeoutMs / 1000, (timeoutMs % 1000) * 1000};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

    struct sockaddr_in dst;
    memset(&dst, 0, sizeof(dst));
    dst.sin_family = AF_INET;
    if (inet_pton(AF_INET, host, &dst.sin_addr) != 1) { close(fd); return NAN; }

    enum { kPayload = 32 };
    uint8_t packet[sizeof(struct icmp) + kPayload];
    memset(packet, 0, sizeof(packet));
    struct icmp *icmp = (struct icmp *)packet;
    icmp->icmp_type = ICMP_ECHO;
    icmp->icmp_code = 0;
    icmp->icmp_id = htons((uint16_t)(getpid() & 0x7fff));
    icmp->icmp_seq = htons(seq);
    memset(packet + sizeof(struct icmp), 0x5a, kPayload);
    icmp->icmp_cksum = MGChecksum(packet, (int)sizeof(packet));

    struct timeval t0;
    gettimeofday(&t0, NULL);

    if (sendto(fd, packet, sizeof(packet), 0, (struct sockaddr *)&dst, sizeof(dst)) < 0) {
        close(fd);
        return NAN;
    }

    uint8_t reply[512];
    ssize_t n = recvfrom(fd, reply, sizeof(reply), 0, NULL, NULL);

    struct timeval t1;
    gettimeofday(&t1, NULL);
    close(fd);

    if (n <= 0) return NAN;

    // macOS 的 SOCK_DGRAM ICMP 回包带 IP 头（首字节 0x45），
    // 需要按 IHL 跳过；少数情况下没有 IP 头，则直接按 ICMP 解析。
    const uint8_t *icmpStart = reply;
    ssize_t icmpLen = n;
    if (n >= (ssize_t)sizeof(struct ip) && (reply[0] >> 4) == 4) {
        int ihl = (reply[0] & 0x0f) * 4;
        if (ihl >= 20 && ihl < n) {
            icmpStart = reply + ihl;
            icmpLen = n - ihl;
        }
    }
    if (icmpLen < (ssize_t)sizeof(struct icmp)) return NAN;
    struct icmp *r = (struct icmp *)icmpStart;
    if (r->icmp_type != ICMP_ECHOREPLY) return NAN;

    double ms = ((t1.tv_sec - t0.tv_sec) * 1000.0) + ((t1.tv_usec - t0.tv_usec) / 1000.0);
    if (ms < 0 || ms > timeoutMs * 4) return NAN;
    return ms;
}

#pragma mark -

@implementation MGNetProbe {
    dispatch_queue_t _queue;
    dispatch_source_t _pingTimer;
    NSUInteger _pingCount;
    NSUInteger _pingSent;
    NSUInteger _pingLost;
    NSUInteger _tickCount;
    BOOL _running;

    MGNetInfo *_info;
    NSURLSession *_session;
    NSTimeInterval _lastIPFetch;
    BOOL _fetchingIP;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _queue = dispatch_queue_create("com.wilkins.monitorgent.net", DISPATCH_QUEUE_SERIAL);
        _info = [[MGNetInfo alloc] init];

        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 6;
        cfg.timeoutIntervalForResource = 8;
        NSString *ver = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
        cfg.HTTPAdditionalHeaders = @{@"User-Agent": [NSString stringWithFormat:@"MonitorGent/%@", ver ?: @"1.0"]};
        _session = [NSURLSession sessionWithConfiguration:cfg];

        NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
        NSString *cached = [d stringForKey:kMGCachedIPKey];
        if (cached.length) _info.publicIP = cached;
        NSString *cachedCountry = [d stringForKey:kMGCachedCountryKey];
        if (cachedCountry.length) _info.publicIPCountry = cachedCountry;
        NSDate *cachedAt = [d objectForKey:kMGCachedIPDateKey];
        if (cachedAt) _lastIPFetch = cachedAt.timeIntervalSince1970;
    }
    return self;
}

- (MGNetInfo *)currentInfo {
    @synchronized (self) {
        MGNetInfo *copy = [[MGNetInfo alloc] init];
        copy.publicIP = _info.publicIP;
        copy.localIP = _info.localIP;
        copy.wifiSSID = _info.wifiSSID;
        copy.publicIPCountry = _info.publicIPCountry;
        copy.pingMs = _info.pingMs;
        copy.pingLatestMs = _info.pingLatestMs;
        copy.pingHost = _info.pingHost;
        copy.pingLoss = _info.pingLoss;
        return copy;
    }
}

#pragma mark 生命周期

- (void)start {
    if (_running) return;
    _running = YES;

    _info.localIP = [self readLocalIP];
    [self refreshWiFiSSID];

    // 延迟：每 2 秒一个回包，够用又不至于太吵
    _pingTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_pingTimer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                              (uint64_t)(2.0 * NSEC_PER_SEC),
                              (uint64_t)(0.2 * NSEC_PER_SEC));
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(_pingTimer, ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        [self pingTick];
    });
    dispatch_resume(_pingTimer);

    [self refreshPublicIP];
}

- (void)stop {
    if (_pingTimer) {
        dispatch_source_cancel(_pingTimer);
        _pingTimer = nil;
    }
    [_session invalidateAndCancel];
    _running = NO;
}

- (void)pingTick {
    // SSID 30 秒刷一次：CoreWLAN 调用不重，但没必要每秒都问
    if (++_tickCount % 15 == 0) [self refreshWiFiSSID];

    NSString *host = _info.pingHost;
    uint16_t seq = (uint16_t)(++_pingCount);
    double ms = MGPingOnce(host.UTF8String, 900, seq);

    // 刚启动的前两次不当样本：套接字/路由可能还没就绪，
    // 一次失败就会被算成「丢包 100%」，面板一打开就红字报警，属于误报。
    BOOL warmup = (_pingCount <= 2);

    @synchronized (self) {
        if (warmup) {
            if (!isnan(ms)) {
                _info.pingLatestMs = ms;
                if (isnan(_info.pingMs)) _info.pingMs = ms;
                else _info.pingMs = _info.pingMs * 0.65 + ms * 0.35;
            }
            return;
        }
        _pingSent++;
        if (isnan(ms)) {
            _pingLost++;
        } else {
            _info.pingLatestMs = ms;
            // 指数平滑，避免数字乱跳
            if (isnan(_info.pingMs)) _info.pingMs = ms;
            else _info.pingMs = _info.pingMs * 0.65 + ms * 0.35;
        }
        if (_pingSent > 20) {
            _pingSent = 20;
            if (_pingLost > 20) _pingLost = 20;
        }
        _info.pingLoss = _pingSent > 0 ? (double)_pingLost / (double)_pingSent : 0;
    }
}

#pragma mark Wi-Fi SSID

- (void)refreshWiFiSSID {
    NSString *ssid = nil;
    @try {
        CWInterface *iface = [CWWiFiClient sharedWiFiClient].interface;
        ssid = iface.ssid;
    } @catch (NSException *e) {
        ssid = nil;   // 权限未授权 / 无 Wi-Fi 硬件时不要崩
    }
    @synchronized (self) {
        _info.wifiSSID = ssid.length ? ssid : nil;
    }
}

#pragma mark 本地 / 公网 IP

- (NSString *)readLocalIP {
    struct ifaddrs *list = NULL;
    if (getifaddrs(&list) != 0 || !list) return nil;

    NSString *fallback = nil;
    NSString *en0 = nil;
    for (struct ifaddrs *ifa = list; ifa; ifa = ifa->ifa_next) {
        if (!ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_INET) continue;
        if (ifa->ifa_flags & IFF_LOOPBACK) continue;
        if (!(ifa->ifa_flags & IFF_UP)) continue;

        char buf[INET_ADDRSTRLEN] = {0};
        struct sockaddr_in *sin = (struct sockaddr_in *)ifa->ifa_addr;
        if (!inet_ntop(AF_INET, &sin->sin_addr, buf, sizeof(buf))) continue;
        NSString *ip = [NSString stringWithUTF8String:buf];
        if (!ip.length) continue;
        if (strncmp(ifa->ifa_name, "en", 2) == 0) { en0 = ip; break; }
        if (!fallback) fallback = ip;
    }
    freeifaddrs(list);
    return en0 ?: fallback;
}

- (void)refreshPublicIP {
    if (_fetchingIP) return;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    // 10 分钟内不重复请求
    if (_lastIPFetch > 0 && now - _lastIPFetch < 600 && _info.publicIP.length) return;

    _fetchingIP = YES;
    // 顺序按国内可达性排：ipinfo / ifconfig.me / oray 实测可用，ipify 兜底
    NSArray<NSString *> *endpoints = @[
        @"https://ipinfo.io/json",   // 同一请求顺便拿国家码，供面板显示国旗
        @"https://ipinfo.io/ip",
        @"https://ifconfig.me/ip",
        @"https://ddns.oray.com/checkip",
        @"https://api.ipify.org",
    ];
    [self tryEndpoint:endpoints index:0];
}

- (void)tryEndpoint:(NSArray<NSString *> *)endpoints index:(NSUInteger)index {
    if (index >= endpoints.count) {
        _fetchingIP = NO;
        return;
    }
    NSURL *url = [NSURL URLWithString:endpoints[index]];
    NSURLSessionDataTask *task = [_session dataTaskWithURL:url
                                         completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSString *ip = nil;
        NSString *country = nil;
        if (data.length && !err) {
            NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            ip = [self extractIP:text];
            country = [self extractCountry:text];
        }
        if (ip.length) {
            @synchronized (self) {
                self->_info.publicIP = ip;
                if (country.length == 2) self->_info.publicIPCountry = country;
            }
            self->_lastIPFetch = [NSDate date].timeIntervalSince1970;
            NSUserDefaults *d = [NSUserDefaults standardUserDefaults];
            [d setObject:ip forKey:kMGCachedIPKey];
            if (country.length == 2) [d setObject:country forKey:kMGCachedCountryKey];
            [d setObject:[NSDate date] forKey:kMGCachedIPDateKey];
            self->_fetchingIP = NO;
        } else {
            [self tryEndpoint:endpoints index:index + 1];
        }
    }];
    [task resume];
}

/// 从 ipinfo JSON 里取两位国家码；纯文本接口返回 nil，不影响 IP 解析。
- (NSString *)extractCountry:(NSString *)text {
    if (!text.length) return nil;
    NSRegularExpression *re = [NSRegularExpression
        regularExpressionWithPattern:@"\"country\"\\s*:\\s*\"([A-Za-z]{2})\""
                             options:0 error:NULL];
    NSTextCheckingResult *m = [re firstMatchInString:text options:0
                                              range:NSMakeRange(0, text.length)];
    if (m && m.numberOfRanges > 1) {
        return [[text substringWithRange:[m rangeAtIndex:1]] uppercaseString];
    }
    return nil;
}

- (NSString *)extractIP:(NSString *)text {
    if (!text.length) return nil;
    // IPv4
    NSRegularExpression *v4 = [NSRegularExpression
        regularExpressionWithPattern:@"\\b(\\d{1,3}\\.\\d{1,3}\\.\\d{1,3}\\.\\d{1,3})\\b"
                             options:0 error:NULL];
    NSTextCheckingResult *m = [v4 firstMatchInString:text options:0
                                               range:NSMakeRange(0, text.length)];
    if (m && m.numberOfRanges > 1) {
        NSString *candidate = [text substringWithRange:[m rangeAtIndex:1]];
        NSArray *parts = [candidate componentsSeparatedByString:@"."];
        BOOL ok = parts.count == 4;
        for (NSString *p in parts) {
            if (p.integerValue < 0 || p.integerValue > 255) ok = NO;
        }
        if (ok) return candidate;
    }
    // IPv6 兜底
    NSRegularExpression *v6 = [NSRegularExpression
        regularExpressionWithPattern:@"\\b([0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{0,4}){2,7})\\b"
                             options:0 error:NULL];
    NSTextCheckingResult *m6 = [v6 firstMatchInString:text options:0
                                                range:NSMakeRange(0, text.length)];
    if (m6 && m6.numberOfRanges > 1) {
        return [text substringWithRange:[m6 rangeAtIndex:1]];
    }
    return nil;
}

@end
