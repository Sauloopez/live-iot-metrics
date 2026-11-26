#ifndef SEGMENTED_MEASUREMENT_STORE_H
#define SEGMENTED_MEASUREMENT_STORE_H

#include <algorithm>
#include <stdio.h>
#include <stdlib.h>
#include <string>
#include <string.h>
#include <vector>
#include "../../domain/repositories/IFileSystem.h"
#include "../../domain/repositories/IMeasurementStore.h"
#include "MeasurementCodec.h"

// Measurement store over any IFileSystem (internal flash or SD).
//
// Measurements are appended to segment files named after their first seq
// (`<dir>/0000000001.cbor`). Releasing confirmed data deletes whole segments, which is much
// safer on flash than rewriting a big file. `<dir>/state.cbor` keeps the confirmed seq and is
// replaced atomically.
//
// Power loss safety:
//  * a record cut in half at the end of a segment is ignored, and new records go to a new
//    segment so nothing is ever appended after damaged bytes;
//  * the state is written before deleting segments; leftovers are cleaned on the next open();
//  * nextSeq is rebuilt from the last segment, so it is never reused after a reset.
//
// Storage full (decision D4): with `minFreeBytes` set, starting a segment while the file
// system has less free space deletes the oldest unconfirmed segment. Its last seq becomes
// `lostSeq` and the sync declares the run with a SKIP frame, so the server knows data is
// missing instead of waiting for it forever. The newest data is kept.
//
// Sequential reads (a sync sends frame after frame) resume at the byte where the previous
// readFrom() stopped instead of decoding the segment again from its start: on flash every
// window read opens the file, so rescanning made each frame slower than the one before.
//
// recordGap() stores a gap marker (GAP_SENSOR_ID) in sequence: a LoRa gateway keeps the runs
// its field nodes declared lost, in order with their measurements.
class SegmentedMeasurementStore : public IMeasurementStore {
public:
    static const uint32_t DEFAULT_RECORDS_PER_SEGMENT = 256;  // ~4 KB, one flash block

    SegmentedMeasurementStore(IFileSystem& fs, const std::string& dir = "/data",
                              uint32_t recordsPerSegment = DEFAULT_RECORDS_PER_SEGMENT, uint64_t minFreeBytes = 0)
        : fs(fs), dir(dir), recordsPerSegment(recordsPerSegment), minFreeBytes(minFreeBytes) {}

    // Loads the state and recovers from an interrupted write. Call once before using the store.
    bool open() {
        if (!fs.mkdirs(dir)) return false;

        state = {1, 0, 0};
        hint = ReadHint{0, 0, 0};
        loadState();
        segments.clear();
        currentCount = 0;

        for (const std::string& name : fs.list(dir)) {
            uint32_t first = 0;
            if (parseSegmentName(name, &first)) {
                segments.push_back(first);
            } else if (endsWith(name, ".tmp")) {
                fs.remove(dir + "/" + name);  // an atomic write that never finished
            }
        }
        std::sort(segments.begin(), segments.end());

        if (!segments.empty()) {
            SegmentScan scan = scanSegment(segments.back(), 0, SIZE_MAX, nullptr);
            if (scan.count > 0) state.nextSeq = std::max(state.nextSeq, scan.lastSeq + 1);
            // Never append after damaged bytes: force the next record into a new segment
            currentCount = scan.clean ? scan.count : recordsPerSegment;
        }
        state.nextSeq = std::max(state.nextSeq, state.firstKept());

        releaseAckedSegments();
        return true;
    }

    bool record(uint32_t ts, uint16_t sensorId, float value, uint32_t* seqOut = nullptr) override {
        if (sensorId == GAP_SENSOR_ID) return false;
        Measurement m{state.nextSeq, ts, sensorId, value};
        if (!append(m)) return false;
        if (seqOut) *seqOut = m.seq;
        return true;
    }

    // Declares the measurements from nextSeq to `lastSeq` as missing: the numbering jumps and
    // the sync sends a SKIP frame for them, in order with the rest
    bool recordGap(uint32_t lastSeq) {
        if (lastSeq < state.nextSeq) return true;  // already past it
        return append(Measurement{lastSeq, state.nextSeq, GAP_SENSOR_ID, 0.0f});
    }

    size_t readFrom(uint32_t fromSeq, size_t maxRecords, const Visitor& visit) override {
        fromSeq = std::max(fromSeq, state.firstKept());
        if (maxRecords == 0 || fromSeq >= state.nextSeq) return 0;

        // Start at the last segment whose first seq is <= fromSeq
        auto it = std::upper_bound(segments.begin(), segments.end(), fromSeq);
        size_t index = (it == segments.begin()) ? 0 : static_cast<size_t>(it - segments.begin()) - 1;

        size_t visited = 0;
        bool stopped = false;
        for (; index < segments.size() && visited < maxRecords && !stopped; index++) {
            uint32_t first = segments[index];
            // Continue where the previous read stopped: every record before that byte has a
            // lower seq (records are in order and the segment only grows at its end)
            size_t startOffset = (hint.segment == first && hint.seq == fromSeq) ? hint.offset : 0;
            scanSegment(first, fromSeq, maxRecords - visited, [&](const Measurement& m, size_t start, size_t end) {
                visited++;
                if (!visit(m)) {
                    hint = ReadHint{first, m.seq, start};
                    stopped = true;
                    return false;
                }
                hint = ReadHint{first, m.seq + 1, end};
                return true;
            }, startOffset);
        }
        return visited;
    }

    bool ack(uint32_t seq) override {
        seq = std::min(seq, state.nextSeq - 1);
        if (seq <= state.ackedSeq) return true;

        StoreStatus updated = state;
        updated.ackedSeq = seq;
        if (!saveState(updated)) return false;  // keep the data if the state can not be saved

        state = updated;
        releaseAckedSegments();
        return true;
    }

    StoreStatus status() const override { return state; }

    size_t segmentCount() const { return segments.size(); }

private:
    struct SegmentScan {
        uint32_t count = 0;    // valid records in the segment
        uint32_t lastSeq = 0;
        bool clean = true;     // false if the segment ends with damaged or cut bytes
    };

    static const size_t READ_WINDOW = 256;

    // Where the last readFrom() stopped: the next record at `offset` of `segment` is the first
    // one with seq >= `seq`
    // No default member initializers: the ESP32 builds use C++11, where they stop it from
    // being an aggregate
    struct ReadHint {
        uint32_t segment;
        uint32_t seq;
        size_t offset;
    };

    IFileSystem& fs;
    std::string dir;
    uint32_t recordsPerSegment;
    uint64_t minFreeBytes;
    StoreStatus state{1, 0, 0};
    std::vector<uint32_t> segments;  // first seq of each segment, ascending
    uint32_t currentCount = 0;       // records in the last segment
    ReadHint hint{0, 0, 0};

    std::string segmentPath(uint32_t first) const {
        char name[24];
        snprintf(name, sizeof(name), "/%010u.cbor", static_cast<unsigned>(first));
        return dir + name;
    }

    std::string statePath() const { return dir + "/state.cbor"; }

    static bool endsWith(const std::string& s, const char* suffix) {
        size_t n = strlen(suffix);
        return s.size() >= n && s.compare(s.size() - n, n, suffix) == 0;
    }

    static bool parseSegmentName(const std::string& name, uint32_t* first) {
        if (name.size() != 15 || !endsWith(name, ".cbor")) return false;
        for (size_t i = 0; i < 10; i++) {
            if (name[i] < '0' || name[i] > '9') return false;
        }
        unsigned long value = strtoul(name.substr(0, 10).c_str(), nullptr, 10);
        if (value == 0 || value > UINT32_MAX) return false;
        *first = static_cast<uint32_t>(value);
        return true;
    }

    void loadState() {
        uint8_t buf[32];
        size_t len = fs.read(statePath(), 0, buf, sizeof(buf));
        StoreStatus loaded{0, 0, 0};
        if (len > 0 && MeasurementCodec::decodeState(buf, len, &loaded)) {
            state = loaded;
        }
    }

    bool saveState(const StoreStatus& s) {
        uint8_t buf[32];
        size_t len = MeasurementCodec::encodeState(s, buf, sizeof(buf));
        return len > 0 && fs.writeAtomic(statePath(), buf, len);
    }

    uint32_t lastSeqOf(size_t index) const {
        return index + 1 < segments.size() ? segments[index + 1] - 1 : state.nextSeq - 1;
    }

    // Writes `m` (a measurement with seq == nextSeq, or a gap marker ending at m.seq)
    bool append(const Measurement& m) {
        uint8_t buf[MeasurementCodec::MAX_RECORD_SIZE];
        size_t len = MeasurementCodec::encode(m, buf, sizeof(buf));
        if (len == 0) return false;

        bool newSegment = segments.empty() || currentCount >= recordsPerSegment;
        if (newSegment && minFreeBytes > 0) {
            makeRoom();
            newSegment = segments.empty() || currentCount >= recordsPerSegment;
        }
        // Segments are named after the first seq they cover (a gap marker covers from nextSeq)
        uint32_t segment = newSegment ? state.nextSeq : segments.back();
        if (!fs.append(segmentPath(segment), buf, len)) return false;

        if (newSegment) {
            segments.push_back(segment);
            currentCount = 0;
        }
        currentCount++;
        state.nextSeq = m.seq + 1;
        return true;
    }

    // Storage full: drops the oldest segments until there is room, remembering what was lost
    void makeRoom() {
        while (!segments.empty() && fs.freeBytes() < minFreeBytes) {
            StoreStatus updated = state;
            updated.lostSeq = std::max(state.lostSeq, lastSeqOf(0));
            if (updated.lostSeq <= state.ackedSeq) updated.lostSeq = state.lostSeq;  // was confirmed
            if (!saveState(updated)) return;
            state = updated;
            if (!fs.remove(segmentPath(segments.front()))) return;
            segments.erase(segments.begin());
            if (segments.empty()) currentCount = 0;
        }
    }

    // Deletes segments whose measurements are all confirmed (or declared lost)
    void releaseAckedSegments() {
        size_t removed = 0;
        uint32_t released = std::max(state.ackedSeq, state.lostSeq);
        while (removed < segments.size() && lastSeqOf(removed) <= released) {
            if (!fs.remove(segmentPath(segments[removed]))) break;  // retried on the next ack/open
            removed++;
        }
        if (removed == 0) return;

        bool currentRemoved = removed == segments.size();
        segments.erase(segments.begin(), segments.begin() + removed);
        if (currentRemoved) currentCount = 0;
    }

    // Decodes a segment with a small fixed buffer, from `startOffset` (a record boundary). Calls
    // `visit(m, start, end)` with the byte range of each record with seq >= fromSeq until `max`
    // records were visited or the visitor returns false. `count` and `clean` describe the
    // whole segment only when scanning from offset 0.
    template <typename Fn>
    SegmentScan scanSegment(uint32_t first, uint32_t fromSeq, size_t max, Fn visit, size_t startOffset = 0) {
        SegmentScan scan;
        std::string path = segmentPath(first);
        uint8_t buf[READ_WINDOW];
        size_t filled = 0;
        size_t offset = startOffset;
        size_t visited = 0;
        bool eof = false;

        while (true) {
            if (!eof && filled < sizeof(buf)) {
                size_t n = fs.read(path, offset, buf + filled, sizeof(buf) - filled);
                offset += n;
                filled += n;
                if (n == 0) eof = true;
            }

            size_t pos = 0;
            size_t base = offset - filled;  // file offset of buf[0]
            while (pos < filled) {
                Measurement m;
                size_t used = 0;
                MeasurementCodec::DecodeResult result =
                    MeasurementCodec::decode(buf + pos, filled - pos, &m, &used);

                if (result == MeasurementCodec::DecodeResult::NeedMore) break;
                if (result == MeasurementCodec::DecodeResult::Invalid) {
                    scan.clean = false;
                    return scan;
                }

                size_t start = base + pos;
                pos += used;
                scan.count++;
                scan.lastSeq = m.seq;
                if (m.seq >= fromSeq && visited < max) {
                    visited++;
                    if (!callVisit(visit, m, start, base + pos) || visited >= max) return scan;
                }
            }

            memmove(buf, buf + pos, filled - pos);
            filled -= pos;

            if (eof) {
                scan.clean = filled == 0;  // leftover bytes: a record cut by a power loss
                return scan;
            }
        }
    }

    static bool callVisit(std::nullptr_t, const Measurement&, size_t, size_t) { return true; }

    template <typename Fn>
    static bool callVisit(Fn& fn, const Measurement& m, size_t start, size_t end) { return fn(m, start, end); }
};

#endif // SEGMENTED_MEASUREMENT_STORE_H
