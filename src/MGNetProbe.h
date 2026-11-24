//
//  MGNetProbe.h
//  MonitorGent
//
//  网络侧的两件事：
//   1) 公共 IP —— 必须走外网查询，因此低频刷新（默认 10 分钟）并落盘缓存，避免每次启动都打接口。
//   2) 延迟 —— 直接发 ICMP Echo。macOS 的 SOCK_DGRAM + IPPROTO_ICMP 不需要 root，
//      实测普通用户可用，所以不必 fork /sbin/ping。
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface MGNetInfo : NSObject
@property (nonatomic, copy, nullable) NSString *publicIP;
@property (nonatomic, copy, nullable) NSString *localIP;
/// 当前 Wi-Fi SSID（CoreWLAN，取不到为 nil）
@property (nonatomic, copy, nullable) NSString *wifiSSID;
/// 公网 IP 所属国家/地区两位码（ipinfo JSON，取不到为 nil）
@property (nonatomic, copy, nullable) NSString *publicIPCountry;
@property (nonatomic) double pingMs;      // 指数平滑后的往返延迟，NAN 表示未知
@property (nonatomic) double pingLatestMs;
@property (nonatomic, copy) NSString *pingHost;
@property (nonatomic) double pingLoss;    // 0…1
@end

@interface MGNetProbe : NSObject

- (void)start;
- (void)stop;

/// 线程安全地取当前快照
- (MGNetInfo *)currentInfo;

/// 强制立刻刷新公网 IP（右键菜单里用）
- (void)refreshPublicIP;

@end

NS_ASSUME_NONNULL_END
