#ifndef LORA_REPORTS_H
#define LORA_REPORTS_H

#include <stdint.h>
#include "../../shared/infrastructure/lora/NodeReportCodec.h"
#include "../infrastructure/LoraSyncTransport.h"

// Status and sensor list of a LoRa field node, sent to its LoRa gateway node, which posts them
// to the server for it (docs/tundra/PLAN.md, phase 6.6). Each call returns the gateway time
// from the ACK (0 if it did not answer), useful to set a clock that is not valid.
namespace LoraReports {

inline uint32_t sendStatus(LoraSyncTransport& transport, const NodeReportCodec::Status& status) {
    uint8_t payload[NodeReportCodec::STATUS_SIZE];
    size_t len = NodeReportCodec::encodeStatus(status, payload, sizeof(payload));
    uint8_t ack[8];
    size_t ackLen = 0;
    if (!transport.send(LoraPacket::TYPE_STATUS, payload, len, ack, sizeof(ack), &ackLen) || ackLen < 8) return 0;
    return LoraPacket::readU32(ack + 4);
}

// Splits the list in as many packets as needed. False if any packet got no ACK
inline bool sendSensors(LoraSyncTransport& transport, const NodeReportCodec::Sensor* sensors, size_t count) {
    size_t next = 0;
    while (next < count) {
        uint8_t payload[LoraPacket::MAX_PAYLOAD];
        size_t first = next;
        size_t len = NodeReportCodec::encodeSensors(sensors, count, first, payload, sizeof(payload), &next);
        if (len == 0) {
            next = first + 1;  // a sensor without a usable type: skip it
            continue;
        }
        uint8_t ack[8];
        size_t ackLen = 0;
        if (!transport.send(LoraPacket::TYPE_SENSORS, payload, len, ack, sizeof(ack), &ackLen)) return false;
    }
    return true;
}

} // namespace LoraReports

#endif // LORA_REPORTS_H
