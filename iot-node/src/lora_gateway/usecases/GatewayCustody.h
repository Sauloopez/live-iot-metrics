#ifndef GATEWAY_CUSTODY_H
#define GATEWAY_CUSTODY_H

#include <stddef.h>
#include <stdint.h>
#include "../../shared/domain/repositories/IPacketCipher.h"
#include "../../shared/infrastructure/lora/LoraPacket.h"
#include "../../shared/infrastructure/lora/ReplayGuard.h"
#include "../../shared/infrastructure/storage/MeasurementCodec.h"
#include "../../shared/infrastructure/sync/Crc16.h"
#include "../../shared/usecases/SyncStream.h"
#include "../../shared/infrastructure/lora/NodeReportCodec.h"
#include "../infrastructure/GatewayOutbox.h"
#include "../infrastructure/OriginStores.h"

// LoRa gateway node, receiving side: takes custody of the measurements of its field nodes
// (docs/tundra/PLAN.md, decision D3). For every valid DATA packet it stores the new
// measurements in the origin's store, with their original seq, and answers an ACK with the
// custody watermark (last seq stored) and its time. The field node releases what the ACK
// confirms, even if the gateway has no network: GatewayForwarder sends it on later.
//
// Only contiguous measurements are kept: resends (seq already stored) are skipped and a gap
// stops the frame, so the watermark never jumps over missing data (the field node resends).
// Two exceptions store a gap marker, which the forwarder declares to the server with a SKIP
// frame so the server does not wait forever:
//   * a SKIP from the field node (it lost data, storage full: decision D4);
//   * a gap before the first frame of an empty store: a new origin, or a gateway that lost
//     its flash with data in custody (decision D9). If the server has that data, nothing is
//     lost.
//
// STATUS and SENSORS packets are turned into the JSON a CoAP node would post and left in the
// outbox for GatewayForwarder; their ACK carries the same watermark and time.
//
// Invalid packets get no answer (bad MIC, replayed counter, unknown version...).
class GatewayCustody {
public:
    enum class Outcome { Stored, Reported, BadPacket, NotData, Replay, BadFrame, NoRoom };

    struct Result {
        Outcome outcome = Outcome::BadPacket;
        uint32_t stored = 0;      // new measurements kept from this packet
        uint32_t custodySeq = 0;  // watermark sent in the ACK
    };

    static const size_t ACK_PAYLOAD_SIZE = 8;

    // `epoch`: boot count of the gateway, saved before receiving anything (see LoraPacket.h).
    // `gatewayMac` goes in the `gw` key of the statuses it forwards
    GatewayCustody(IPacketCipher& cipher, OriginStores& origins, GatewayOutbox& outbox, const uint8_t gatewayMac[6],
                   uint16_t epoch)
        : cipher(cipher), origins(origins), outbox(outbox), epoch(epoch) {
        memcpy(this->gatewayMac, gatewayMac, 6);
    }

    // Handles one received packet. Returns the length of the ACK written to `ack`, or 0 when
    // nothing must be sent back.
    size_t handle(const uint8_t* packet, size_t len, uint32_t now, uint8_t* ack, size_t cap, Result* result = nullptr) {
        Result local;
        Result& r = result ? *result : local;
        r = Result();

        LoraPacket::Header header;
        uint8_t frame[LoraPacket::MAX_PAYLOAD];
        size_t frameLen = 0;
        if (LoraPacket::open(cipher, packet, len, &header, frame, sizeof(frame), &frameLen) !=
            LoraPacket::Status::Ok) {
            return 0;
        }
        if (header.type == LoraPacket::TYPE_STATUS || header.type == LoraPacket::TYPE_SENSORS) {
            return report(header, frame, frameLen, now, ack, cap, r);
        }
        if (header.type != LoraPacket::TYPE_DATA) {
            r.outcome = Outcome::NotData;
            return 0;
        }
        if (!validFrame(frame, frameLen)) {
            r.outcome = Outcome::BadFrame;
            return 0;
        }
        OriginStores::Origin* origin = origins.get(header.mac);
        if (!origin) {
            r.outcome = Outcome::NoRoom;
            return 0;
        }
        // Checked last: a packet that is dropped for another reason does not use up its counter
        if (!guard.accept(header.mac, header.counter)) {
            r.outcome = Outcome::Replay;
            return 0;
        }

        r.stored = store(*origin->store, frame, frameLen);
        r.custodySeq = origin->store->status().nextSeq - 1;
        r.outcome = Outcome::Stored;
        return sealAck(header, r.custodySeq, now, ack, cap);
    }

private:
    IPacketCipher& cipher;
    OriginStores& origins;
    GatewayOutbox& outbox;
    uint8_t gatewayMac[6];
    uint16_t epoch;
    ReplayGuard guard;

    size_t report(const LoraPacket::Header& header, const uint8_t* payload, size_t len, uint32_t now, uint8_t* ack,
                  size_t cap, Result& r) {
        std::string json;
        const char* path;
        if (header.type == LoraPacket::TYPE_STATUS) {
            NodeReportCodec::Status status;
            if (NodeReportCodec::decodeStatus(payload, len, &status)) {
                json = NodeReportCodec::statusJson(header.mac, gatewayMac, status);
            }
            path = "status";
        } else {
            json = NodeReportCodec::sensorsJson(header.mac, payload, len);
            path = "sensors";
        }
        if (json.empty()) {
            r.outcome = Outcome::BadFrame;
            return 0;
        }
        if (!guard.accept(header.mac, header.counter)) {
            r.outcome = Outcome::Replay;
            return 0;
        }
        outbox.add(path, header.mac, json);

        OriginStores::Origin* origin = origins.find(header.mac);
        r.custodySeq = origin ? origin->store->status().nextSeq - 1 : 0;
        r.outcome = Outcome::Reported;
        return sealAck(header, r.custodySeq, now, ack, cap);
    }

    size_t sealAck(const LoraPacket::Header& request, uint32_t custodySeq, uint32_t now, uint8_t* ack, size_t cap) {
        uint8_t payload[ACK_PAYLOAD_SIZE];
        LoraPacket::writeU32(payload, custodySeq);
        LoraPacket::writeU32(payload + 4, now);
        LoraPacket::Header ackHeader = request;
        ackHeader.type = LoraPacket::TYPE_ACK;
        ackHeader.epoch = epoch;
        return LoraPacket::seal(cipher, ackHeader, payload, sizeof(payload), ack, cap);
    }

    static const size_t RECORDS_OFFSET = SyncStream::HEADER_SIZE;

    static bool validFrame(const uint8_t* frame, size_t len) {
        bool data = frame[0] == SyncStream::FRAME_DATA && len >= SyncStream::HEADER_SIZE + SyncStream::CRC_SIZE;
        bool skip = frame[0] == SyncStream::FRAME_SKIP && len == SyncStream::SKIP_SIZE;
        if (!data && !skip) return false;
        uint16_t crc = frame[len - 2] | (frame[len - 1] << 8);
        return Crc16::compute(frame, len - 2) == crc;
    }

    static uint32_t store(SegmentedMeasurementStore& store, const uint8_t* frame, size_t len) {
        if (frame[0] == SyncStream::FRAME_SKIP) {
            uint32_t from = LoraPacket::readU32(frame + 3);
            uint32_t to = LoraPacket::readU32(frame + 7);
            if (from <= store.status().nextSeq && to >= from) store.recordGap(to);
            return 0;
        }

        uint8_t count = frame[7];
        uint32_t firstSeq = LoraPacket::readU32(frame + 3);
        StoreStatus status = store.status();
        bool empty = status.nextSeq == 1 && status.ackedSeq == 0;
        if (count > 0 && firstSeq > 1 && empty) store.recordGap(firstSeq - 1);

        const uint8_t* p = frame + RECORDS_OFFSET;
        const uint8_t* end = frame + len - SyncStream::CRC_SIZE;
        uint32_t stored = 0;
        for (uint8_t i = 0; i < count && p < end; i++) {
            Measurement m;
            size_t used = 0;
            if (MeasurementCodec::decode(p, end - p, &m, &used) != MeasurementCodec::DecodeResult::Ok) break;
            p += used;

            uint32_t expected = store.status().nextSeq;
            if (m.seq < expected) continue;  // already in custody
            if (m.seq > expected) break;     // gap: wait for the missing ones
            if (!store.record(m.ts, m.sensorId, m.value)) break;
            stored++;
        }
        return stored;
    }
};

#endif // GATEWAY_CUSTODY_H
