//
//  MGSMC.m
//  MonitorGent
//

#import "MGSMC.h"
#import <IOKit/IOKitLib.h>
#include <string.h>
#include <stdlib.h>

#pragma mark - 与内核交换的结构体

typedef struct {
    uint32_t key;
    struct { uint8_t major, minor, build, reserved; uint16_t release; } vers;
    struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } pLimitData;
    struct { uint32_t dataSize; uint32_t dataType; uint8_t dataAttributes; } keyInfo;
    uint8_t result, status, data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCParamStruct;

_Static_assert(sizeof(SMCParamStruct) == 80, "SMCParamStruct 必须是 80 字节");

static io_connect_t g_smc = 0;

static uint32_t mg_fourcc(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24) | ((uint32_t)(uint8_t)s[1] << 16) |
           ((uint32_t)(uint8_t)s[2] << 8) | (uint32_t)(uint8_t)s[3];
}

static void mg_code_to_str(uint32_t code, char out[5]) {
    char raw[4] = {
        (char)((code >> 24) & 0xff), (char)((code >> 16) & 0xff),
        (char)((code >> 8) & 0xff),  (char)(code & 0xff)
    };
    int n = 0;
    for (int i = 0; i < 4; i++) {
        if (raw[i] == 0 || raw[i] == ' ') continue;
        out[n++] = raw[i];
    }
    out[n] = 0;
}

static int mg_call(SMCParamStruct *in, SMCParamStruct *out) {
    size_t outSize = sizeof(*out);
    kern_return_t kr = IOConnectCallStructMethod(g_smc, 2, in, sizeof(*in), out, &outSize);
    return kr == KERN_SUCCESS && out->result == 0;
}

#pragma mark - 开关

BOOL MGSMCOpen(void) {
    if (g_smc) return YES;
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault,
                                                      IOServiceMatching("AppleSMC"));
    if (!service) return NO;
    io_connect_t conn = 0;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &conn);
    IOObjectRelease(service);
    if (kr != KERN_SUCCESS) return NO;
    g_smc = conn;
    return YES;
}

void MGSMCClose(void) {
    if (g_smc) { IOServiceClose(g_smc); g_smc = 0; }
}

BOOL MGSMCIsOpen(void) { return g_smc != 0; }

#pragma mark - 读

static BOOL mg_key_info(uint32_t code, uint32_t *size, char type[5]) {
    SMCParamStruct in = {0}, out = {0};
    in.key = code;
    in.data8 = 9;   // kSMCGetKeyInfo
    if (!mg_call(&in, &out)) return NO;
    *size = (uint32_t)out.keyInfo.dataSize;
    mg_code_to_str(out.keyInfo.dataType, type);
    return YES;
}

BOOL MGSMCReadRaw(uint32_t code, uint32_t size, uint8_t *out32) {
    if (!g_smc || size > 32) return NO;
    SMCParamStruct in = {0}, out = {0};
    in.key = code;
    in.keyInfo.dataSize = size;
    in.data8 = 5;   // kSMCReadKey
    if (!mg_call(&in, &out)) return NO;
    memcpy(out32, out.bytes, size);
    return YES;
}

BOOL MGSMCValue(const MGSMCKey *key, double *out) {
    uint8_t b[32] = {0};
    if (!key || !out) return NO;
    if (!MGSMCReadRaw(key->code, key->size, b)) return NO;

    const char *t = key->type;
    if (strcmp(t, "flt") == 0 && key->size == 4) {
        float f;
        memcpy(&f, b, 4);
        if (isnan(f) || isinf(f)) return NO;
        *out = f;
        return YES;
    }
    if (strcmp(t, "sp78") == 0 && key->size == 2) {     // 有符号 16.16
        int16_t raw = (int16_t)(((uint16_t)b[0] << 8) | b[1]);
        *out = (double)raw / 256.0;
        return YES;
    }
    if (strcmp(t, "fpe2") == 0 && key->size == 2) {     // 无符号 14.2
        uint16_t raw = (uint16_t)(((uint16_t)b[0] << 8) | b[1]);
        *out = (double)raw / 4.0;
        return YES;
    }
    if (strcmp(t, "sp87") == 0 && key->size == 2) {
        int16_t raw = (int16_t)(((uint16_t)b[0] << 8) | b[1]);
        *out = (double)raw / 128.0;
        return YES;
    }
    if (strcmp(t, "ui8") == 0 && key->size == 1)  { *out = (double)b[0]; return YES; }
    if (strcmp(t, "ui16") == 0 && key->size == 2) { *out = (double)(((uint16_t)b[0] << 8) | b[1]); return YES; }
    if (strcmp(t, "ui32") == 0 && key->size == 4) {
        *out = (double)(((uint32_t)b[0] << 24) | ((uint32_t)b[1] << 16) |
                        ((uint32_t)b[2] << 8) | (uint32_t)b[3]);
        return YES;
    }
    if (strcmp(t, "si8") == 0 && key->size == 1)  { *out = (double)(int8_t)b[0]; return YES; }
    if (strcmp(t, "si16") == 0 && key->size == 2) { *out = (double)(int16_t)(((uint16_t)b[0] << 8) | b[1]); return YES; }
    if (strcmp(t, "flag") == 0) { *out = b[0] ? 1 : 0; return YES; }
    return NO;
}

BOOL MGSMCReadNamed(const char *name, double *out) {
    if (!g_smc || !name || strlen(name) != 4) return NO;
    MGSMCKey key = {0};
    key.code = mg_fourcc(name);
    strncpy(key.name, name, sizeof(key.name) - 1);
    if (!mg_key_info(key.code, &key.size, key.type)) return NO;
    return MGSMCValue(&key, out);
}

#pragma mark - 枚举

int MGSMCListKeys(MGSMCKey **outKeys) {
    *outKeys = NULL;
    if (!g_smc) return 0;

    double countValue = 0;
    if (!MGSMCReadNamed("#KEY", &countValue)) return 0;
    uint32_t count = (uint32_t)countValue;
    if (count == 0 || count > 8192) return 0;

    MGSMCKey *keys = calloc(count, sizeof(MGSMCKey));
    if (!keys) return 0;

    uint32_t n = 0;
    for (uint32_t i = 0; i < count; i++) {
        SMCParamStruct in = {0}, out = {0};
        in.data8 = 8;      // kSMCGetKeyFromIndex
        in.data32 = i;
        if (!mg_call(&in, &out)) continue;

        char name[5];
        mg_code_to_str(out.key, name);
        if (!name[0]) continue;

        MGSMCKey k = {0};
        strncpy(k.name, name, sizeof(k.name) - 1);
        k.code = out.key;
        if (!mg_key_info(k.code, &k.size, k.type)) continue;
        keys[n++] = k;
    }
    *outKeys = keys;
    return (int)n;
}

#pragma mark - 写

BOOL MGSMCWriteRaw(uint32_t code, const uint8_t *bytes, uint32_t size) {
    if (!g_smc || !bytes || size == 0 || size > 32) return NO;
    SMCParamStruct in = {0}, out = {0};
    in.key = code;
    in.keyInfo.dataSize = size;
    in.data8 = 6;   // kSMCWriteKey
    memcpy(in.bytes, bytes, size);
    return mg_call(&in, &out);
}

BOOL MGSMCWriteNamed(const char *name, const void *bytes, uint32_t size) {
    if (!g_smc || !name || strlen(name) != 4 || !bytes || size == 0 || size > 32) return NO;
    uint32_t code = mg_fourcc(name);
    uint32_t realSize = 0;
    char type[5] = {0};
    if (!mg_key_info(code, &realSize, type)) return NO;
    if (realSize != size) return NO;
    return MGSMCWriteRaw(code, (const uint8_t *)bytes, size);
}

BOOL MGSMCWriteFloatNamed(const char *name, float value) {
    if (!g_smc || !name) return NO;
    uint32_t code = mg_fourcc(name);
    uint32_t size = 0;
    char type[5] = {0};
    if (!mg_key_info(code, &size, type)) return NO;
    if (strcmp(type, "flt") != 0 || size != 4) return NO;
    return MGSMCWriteRaw(code, (const uint8_t *)&value, 4);
}

BOOL MGSMCWriteU8Named(const char *name, uint8_t value) {
    if (!g_smc || !name) return NO;
    uint32_t code = mg_fourcc(name);
    uint32_t size = 0;
    char type[5] = {0};
    if (!mg_key_info(code, &size, type)) return NO;
    if (strcmp(type, "ui8") != 0 || size != 1) return NO;
    return MGSMCWriteRaw(code, &value, 1);
}
