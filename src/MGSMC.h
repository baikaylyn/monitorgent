//
//  MGSMC.h
//  MonitorGent
//
//  AppleSMC 的最薄一层封装。数据结构与 IOConnectCallStructMethod 的用法
//  沿用 PowerProbe/probe.c 的实测结论（SMCParamStruct 必须 80 字节）。
//
//  注意：读取 SMC 不需要 root，但更换 key 前应先用 --dump 确认芯片上真实存在的
//  键名与数据类型（flt / sp78 / fpe2 / ui8 …），不要凭猜测。
//

#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

/// 一个 SMC 键的描述。name 已去掉末尾空格，type 已去掉填充空格。
typedef struct {
    char name[8];
    uint32_t code;
    char type[5];
    uint32_t size;
} MGSMCKey;

BOOL MGSMCOpen(void);
void MGSMCClose(void);
BOOL MGSMCIsOpen(void);

/// 直接读原始字节，size 由 keyInfo 决定
BOOL MGSMCReadRaw(uint32_t code, uint32_t size, uint8_t *out32);

/// 按数据类型解码成 double（flt / sp78 / fpe2 / ui8..32 / si8..16 / flag）
BOOL MGSMCValue(const MGSMCKey *key, double *out);

/// 便捷：按名字读一个数值
BOOL MGSMCReadNamed(const char *name, double *out);

/// 枚举全部键。返回数量，*outKeys 由调用方 free()
int MGSMCListKeys(MGSMCKey *_Nullable *_Nonnull outKeys);

#pragma mark - 写（需要 root）

/// 写原始字节。size 必须等于该键在芯片上的真实长度（先查 keyInfo），不要超长。
BOOL MGSMCWriteRaw(uint32_t code, const uint8_t *bytes, uint32_t size);

/// 在已打开的连接上写一个键：先校验键存在，且大小与给出的一致
BOOL MGSMCWriteNamed(const char *name, const void *bytes, uint32_t size);

/// 便捷：写 flt（4 字节）与 ui8（1 字节），写前校验键的数据类型
BOOL MGSMCWriteFloatNamed(const char *name, float value);
BOOL MGSMCWriteU8Named(const char *name, uint8_t value);

NS_ASSUME_NONNULL_END
