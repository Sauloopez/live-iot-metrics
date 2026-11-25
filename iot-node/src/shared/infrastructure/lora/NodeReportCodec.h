#ifndef NODE_REPORT_CODEC_H
#define NODE_REPORT_CODEC_H

#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <string>
#include "LoraPacket.h"

// Status and sensor list of a LoRa field node, sent to its LoRa gateway node in binary (the
// JSON of `POST /status` does not fit comfortably in a LoRa packet). The gateway turns them
// back into the same JSON a CoAP node posts, adding `"gw"` (its own MAC).
//
// STATUS payload (STATUS_SIZE bytes, little endian):
//   clock u32 · clock_valid u8 · battery_mv u16 · battery_percent u8 · next_seq u32 ·
//   acked_seq u32 · free_bytes u32 · total_bytes u32 · failed_writes u16 · dropped u16 ·
//   boot_count u32 · awake_s u32 · reset_reason u8 · low_power u8
//
// SENSORS payload: count u8, then per sensor: id u16 · precision f32 · type_len u8 · type.
// A long list goes in several packets; the server adds sensors, it never removes them.
namespace NodeReportCodec {

static const size_t STATUS_SIZE = 38;
static const size_t MAX_TYPE_LEN = 31;
static const size_t MAX_JSON = 512;

struct Status {
    uint32_t clock = 0;
    bool clockValid = false;
    uint16_t batteryMv = 0;
    uint8_t batteryPercent = 0;
    uint32_t nextSeq = 1;
    uint32_t ackedSeq = 0;
    uint32_t freeBytes = 0;
    uint32_t totalBytes = 0;
    uint16_t failedWrites = 0;
    uint16_t dropped = 0;
    uint32_t bootCount = 0;
    uint32_t awakeSeconds = 0;
    uint8_t resetReason = 0;
    bool lowPower = false;
};

struct Sensor {
    uint16_t id;
    const char* type;
    float precision;
};

namespace detail {

inline void put16(uint8_t*& p, uint16_t v) {
    *p++ = v & 0xFF;
    *p++ = v >> 8;
}
inline void put32(uint8_t*& p, uint32_t v) {
    LoraPacket::writeU32(p, v);
    p += 4;
}
inline uint16_t get16(const uint8_t*& p) {
    uint16_t v = p[0] | (p[1] << 8);
    p += 2;
    return v;
}
inline uint32_t get32(const uint8_t*& p) {
    uint32_t v = LoraPacket::readU32(p);
    p += 4;
    return v;
}

// Sensor types come from the catalog: keep only [a-z0-9_] so the JSON never needs escaping
inline size_t cleanType(const char* in, size_t len, char* out) {
    size_t n = 0;
    for (size_t i = 0; i < len && n < MAX_TYPE_LEN; i++) {
        char c = in[i];
        if (c >= 'A' && c <= 'Z') c = c - 'A' + 'a';
        if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_') out[n++] = c;
    }
    out[n] = 0;
    return n;
}

inline std::string macString(const uint8_t mac[6]) {
    char s[18];
    snprintf(s, sizeof(s), "%02X:%02X:%02X:%02X:%02X:%02X", mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
    return s;
}

} // namespace detail

inline size_t encodeStatus(const Status& s, uint8_t* out, size_t cap) {
    if (cap < STATUS_SIZE) return 0;
    uint8_t* p = out;
    detail::put32(p, s.clock);
    *p++ = s.clockValid ? 1 : 0;
    detail::put16(p, s.batteryMv);
    *p++ = s.batteryPercent;
    detail::put32(p, s.nextSeq);
    detail::put32(p, s.ackedSeq);
    detail::put32(p, s.freeBytes);
    detail::put32(p, s.totalBytes);
    detail::put16(p, s.failedWrites);
    detail::put16(p, s.dropped);
    detail::put32(p, s.bootCount);
    detail::put32(p, s.awakeSeconds);
    *p++ = s.resetReason;
    *p++ = s.lowPower ? 1 : 0;
    return p - out;
}

inline bool decodeStatus(const uint8_t* in, size_t len, Status* s) {
    if (len != STATUS_SIZE) return false;
    const uint8_t* p = in;
    s->clock = detail::get32(p);
    s->clockValid = *p++ != 0;
    s->batteryMv = detail::get16(p);
    s->batteryPercent = *p++;
    s->nextSeq = detail::get32(p);
    s->ackedSeq = detail::get32(p);
    s->freeBytes = detail::get32(p);
    s->totalBytes = detail::get32(p);
    s->failedWrites = detail::get16(p);
    s->dropped = detail::get16(p);
    s->bootCount = detail::get32(p);
    s->awakeSeconds = detail::get32(p);
    s->resetReason = *p++;
    s->lowPower = *p++ != 0;
    return true;
}

// `POST /status` body for the field node `mac`, forwarded by the gateway `gateway`
inline std::string statusJson(const uint8_t mac[6], const uint8_t gateway[6], const Status& s) {
    char json[MAX_JSON];
    uint32_t pending = s.nextSeq > s.ackedSeq ? s.nextSeq - 1 - s.ackedSeq : 0;
    snprintf(json, sizeof(json),
             "{\"mc\":\"%s\",\"v\":\"lora_field\",\"gw\":\"%s\","
             "\"c\":{\"t\":%lu,\"v\":%s},\"b\":{\"mv\":%u,\"p\":%u},"
             "\"st\":{\"n\":%lu,\"a\":%lu,\"pd\":%lu,\"f\":%lu,\"tt\":%lu,\"fw\":%u,\"dr\":%u},"
             "\"pw\":{\"bc\":%lu,\"aw\":%llu,\"rr\":%u,\"lp\":%s}}",
             detail::macString(mac).c_str(), detail::macString(gateway).c_str(),
             static_cast<unsigned long>(s.clock), s.clockValid ? "true" : "false", s.batteryMv, s.batteryPercent,
             static_cast<unsigned long>(s.nextSeq), static_cast<unsigned long>(s.ackedSeq),
             static_cast<unsigned long>(pending), static_cast<unsigned long>(s.freeBytes),
             static_cast<unsigned long>(s.totalBytes), s.failedWrites, s.dropped,
             static_cast<unsigned long>(s.bootCount), static_cast<unsigned long long>(s.awakeSeconds) * 1000ULL,
             s.resetReason, s.lowPower ? "true" : "false");
    return json;
}

// Encodes sensors from `first` on into one payload. Returns its length and sets `*next` to the
// first sensor that did not fit (== count when all were encoded)
inline size_t encodeSensors(const Sensor* sensors, size_t count, size_t first, uint8_t* out, size_t cap,
                            size_t* next) {
    *next = first;
    if (cap < 1) return 0;
    uint8_t* p = out + 1;
    uint8_t n = 0;
    for (size_t i = first; i < count && n < 255; i++) {
        char type[MAX_TYPE_LEN + 1];
        size_t typeLen = detail::cleanType(sensors[i].type, strlen(sensors[i].type), type);
        if (typeLen == 0) {  // nothing usable left of the type: the server could not use it
            *next = i + 1;
            continue;
        }
        size_t need = 2 + 4 + 1 + typeLen;
        if (static_cast<size_t>(p - out) + need > cap) break;
        detail::put16(p, sensors[i].id);
        memcpy(p, &sensors[i].precision, 4);  // IEEE 754, little endian on ESP32 and PC
        p += 4;
        *p++ = static_cast<uint8_t>(typeLen);
        memcpy(p, type, typeLen);
        p += typeLen;
        n++;
        *next = i + 1;
    }
    out[0] = n;
    return n ? static_cast<size_t>(p - out) : 0;
}

// `POST /sensors` body for the field node `mac`. Empty string if the payload is malformed
inline std::string sensorsJson(const uint8_t mac[6], const uint8_t* in, size_t len) {
    if (len < 1 || in[0] == 0) return "";
    std::string json = "{\"mc\":\"" + detail::macString(mac) + "\",\"d\":[";
    const uint8_t* p = in + 1;
    const uint8_t* end = in + len;
    for (uint8_t i = 0; i < in[0]; i++) {
        if (end - p < 7) return "";
        uint16_t id = detail::get16(p);
        float precision;
        memcpy(&precision, p, 4);
        p += 4;
        uint8_t typeLen = *p++;
        if (typeLen > MAX_TYPE_LEN || end - p < typeLen) return "";
        char type[MAX_TYPE_LEN + 1];
        size_t clean = detail::cleanType(reinterpret_cast<const char*>(p), typeLen, type);
        p += typeLen;
        if (clean == 0 || precision - precision != 0) return "";  // no type, NaN or infinite

        char item[96];
        snprintf(item, sizeof(item), "%s{\"i\":%u,\"t\":\"%s\",\"pr\":%.7g}", i ? "," : "", id, type,
                 static_cast<double>(precision));
        json += item;
    }
    if (p != end) return "";
    return json + "]}";
}

} // namespace NodeReportCodec

#endif // NODE_REPORT_CODEC_H
