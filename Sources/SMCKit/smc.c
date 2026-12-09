#include "smc.h"
#include <string.h>

// Layout of the struct the AppleSMC user client expects (80 bytes), as used by smcFanControl,
// Stats and every other SMC tool.
typedef struct { char major, minor, build, reserved; uint16_t release; } SMCVers;
typedef struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } SMCPLimit;
typedef struct { uint32_t dataSize; uint32_t dataType; char dataAttributes; } SMCKeyInfo;
typedef struct {
    uint32_t key;
    SMCVers vers;
    SMCPLimit pLimitData;
    SMCKeyInfo keyInfo;
    char result, status, data8;
    uint32_t data32;
    uint8_t bytes[32];
} SMCKeyData;

enum { kKernelIndexSMC = 2, kCmdReadBytes = 5, kCmdWriteBytes = 6, kCmdReadIndex = 8, kCmdReadKeyInfo = 9 };

static uint32_t fourcc(const char *s) {
    return ((uint32_t)(uint8_t)s[0] << 24) | ((uint32_t)(uint8_t)s[1] << 16) | ((uint32_t)(uint8_t)s[2] << 8) | (uint32_t)(uint8_t)s[3];
}

static void unfourcc(uint32_t v, char out[5]) {
    out[0] = (char)(v >> 24); out[1] = (char)(v >> 16); out[2] = (char)(v >> 8); out[3] = (char)v; out[4] = 0;
}

static bool call(io_connect_t conn, SMCKeyData *in, SMCKeyData *out) {
    size_t outSize = sizeof(SMCKeyData);
    kern_return_t kr = IOConnectCallStructMethod(conn, kKernelIndexSMC, in, sizeof(SMCKeyData), out, &outSize);
    return kr == KERN_SUCCESS && out->result == 0;
}

io_connect_t smc_open(void) {
    io_service_t svc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!svc) return 0;
    io_connect_t conn = 0;
    kern_return_t kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
    IOObjectRelease(svc);
    return kr == KERN_SUCCESS ? conn : 0;
}

void smc_close(io_connect_t conn) {
    if (conn) IOServiceClose(conn);
}

static bool key_info(io_connect_t conn, const char *key, SMCKeyInfo *info) {
    SMCKeyData in = {0}, out = {0};
    in.key = fourcc(key);
    in.data8 = kCmdReadKeyInfo;
    if (!call(conn, &in, &out)) return false;
    *info = out.keyInfo;
    return true;
}

bool smc_read_raw(io_connect_t conn, const char *key, char type[5], uint8_t bytes[32], uint32_t *size) {
    if (!conn || strlen(key) != 4) return false;
    SMCKeyInfo info;
    if (!key_info(conn, key, &info) || info.dataSize == 0 || info.dataSize > 32) return false;
    SMCKeyData in = {0}, out = {0};
    in.key = fourcc(key);
    in.keyInfo.dataSize = info.dataSize;
    in.data8 = kCmdReadBytes;
    if (!call(conn, &in, &out)) return false;
    unfourcc(info.dataType, type);
    memcpy(bytes, out.bytes, 32);
    *size = info.dataSize;
    return true;
}

bool smc_read_number(io_connect_t conn, const char *key, double *out) {
    char t[5]; uint8_t b[32]; uint32_t n;
    if (!smc_read_raw(conn, key, t, b, &n)) return false;
    if (!strcmp(t, "flt ") && n == 4) { float f; memcpy(&f, b, 4); *out = f; return true; }
    if ((!strcmp(t, "ui8 ") || !strcmp(t, "flag")) && n >= 1) { *out = b[0]; return true; }
    if (!strcmp(t, "si8 ") && n >= 1) { *out = (int8_t)b[0]; return true; }
    if (!strcmp(t, "ui16") && n == 2) { *out = (uint16_t)((b[0] << 8) | b[1]); return true; }
    if (!strcmp(t, "si16") && n == 2) { *out = (int16_t)((b[0] << 8) | b[1]); return true; }
    if (!strcmp(t, "ui32") && n == 4) { *out = ((uint32_t)b[0] << 24) | ((uint32_t)b[1] << 16) | ((uint32_t)b[2] << 8) | b[3]; return true; }
    if (!strcmp(t, "sp78") && n == 2) { *out = (int16_t)((b[0] << 8) | b[1]) / 256.0; return true; }
    if (!strcmp(t, "fpe2") && n == 2) { *out = ((b[0] << 8) | b[1]) / 4.0; return true; }
    return false;
}

bool smc_write_number(io_connect_t conn, const char *key, double value) {
    if (!conn || strlen(key) != 4) return false;
    SMCKeyInfo info;
    if (!key_info(conn, key, &info)) return false;
    char t[5]; unfourcc(info.dataType, t);
    SMCKeyData in = {0}, out = {0};
    in.key = fourcc(key);
    in.data8 = kCmdWriteBytes;
    in.keyInfo.dataSize = info.dataSize;
    if (!strcmp(t, "flt ") && info.dataSize == 4) {
        float f = (float)value; memcpy(in.bytes, &f, 4);
    } else if ((!strcmp(t, "ui8 ") || !strcmp(t, "flag")) && info.dataSize == 1) {
        in.bytes[0] = (uint8_t)value;
    } else if (!strcmp(t, "fpe2") && info.dataSize == 2) {
        uint16_t v = (uint16_t)(value * 4); in.bytes[0] = v >> 8; in.bytes[1] = v & 0xFF;
    } else {
        return false;
    }
    return call(conn, &in, &out);
}

uint32_t smc_key_count(io_connect_t conn) {
    double n = 0;
    return smc_read_number(conn, "#KEY", &n) ? (uint32_t)n : 0;
}

bool smc_key_at(io_connect_t conn, uint32_t index, char out[5]) {
    SMCKeyData in = {0}, res = {0};
    in.data8 = kCmdReadIndex;
    in.data32 = index;
    if (!call(conn, &in, &res)) return false;
    unfourcc(res.key, out);
    return true;
}
