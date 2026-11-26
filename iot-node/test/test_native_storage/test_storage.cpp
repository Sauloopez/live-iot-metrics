// Native (PC) tests for the measurement store: run with `pio test -e native`.
#include <unity.h>
#include <vector>
#include "InMemoryFileSystem.h"
#include "../../src/shared/infrastructure/storage/MeasurementCodec.h"
#include "../../src/shared/infrastructure/storage/SegmentedMeasurementStore.h"

static InMemoryFileSystem* fs;

// A sync reads frame after frame: each frame must continue where the previous one stopped,
// not decode the segment again from its start (that made every frame slower on the board)
void test_sequential_reads_do_not_rescan_the_segment(void) {
    SegmentedMeasurementStore store(*fs, "/data", 256);
    TEST_ASSERT_TRUE(store.open());
    for (uint32_t i = 0; i < 256; i++) TEST_ASSERT_TRUE(store.record(1762000000 + i, 1, i * 0.5f));

    fs->reads = 0;
    uint32_t cursor = 1;
    uint32_t expected = 1;
    while (cursor <= 256) {
        size_t n = store.readFrom(cursor, 16, [&](const Measurement& m) {
            TEST_ASSERT_EQUAL_UINT32(expected++, m.seq);
            return true;
        });
        TEST_ASSERT_EQUAL(16, n);
        cursor += 16;
    }
    // 16 frames of ~16 records: about two window reads each. Rescanning took ~150.
    TEST_ASSERT_LESS_THAN(40, fs->reads);

    // A record the visitor refused is the first one of the next read
    uint32_t refused = 0;
    store.readFrom(100, 16, [&](const Measurement& m) {
        if (m.seq == 104) {
            refused = m.seq;
            return false;
        }
        return true;
    });
    TEST_ASSERT_EQUAL_UINT32(104, refused);
    uint32_t firstAgain = 0;
    store.readFrom(104, 1, [&](const Measurement& m) {
        firstAgain = m.seq;
        return true;
    });
    TEST_ASSERT_EQUAL_UINT32(104, firstAgain);

    // Jumping back (a resumed sync) still reads the right records
    uint32_t firstBack = 0;
    store.readFrom(3, 1, [&](const Measurement& m) {
        firstBack = m.seq;
        return true;
    });
    TEST_ASSERT_EQUAL_UINT32(3, firstBack);
}

void setUp(void) { fs = new InMemoryFileSystem(); }
void tearDown(void) { delete fs; }

static std::vector<Measurement> readAll(SegmentedMeasurementStore& store, uint32_t from = 1,
                                        size_t max = SIZE_MAX) {
    std::vector<Measurement> out;
    store.readFrom(from, max, [&](const Measurement& m) {
        out.push_back(m);
        return true;
    });
    return out;
}

static void recordMany(SegmentedMeasurementStore& store, uint32_t count) {
    for (uint32_t i = 0; i < count; i++) {
        TEST_ASSERT_TRUE(store.record(1700000000 + i, i % 4, i * 0.5f));
    }
}

// --- Codec ---

void test_codec_round_trip(void) {
    Measurement in{4000000000u, 1762000000u, 65535, -12.75f};
    uint8_t buf[MeasurementCodec::MAX_RECORD_SIZE];
    size_t len = MeasurementCodec::encode(in, buf, sizeof(buf));
    TEST_ASSERT_GREATER_THAN(0, len);
    TEST_ASSERT_LESS_OR_EQUAL(MeasurementCodec::MAX_RECORD_SIZE, len);

    Measurement out{};
    size_t used = 0;
    TEST_ASSERT_TRUE(MeasurementCodec::decode(buf, len, &out, &used) == MeasurementCodec::DecodeResult::Ok);
    TEST_ASSERT_EQUAL_UINT32(len, used);
    TEST_ASSERT_EQUAL_UINT32(in.seq, out.seq);
    TEST_ASSERT_EQUAL_UINT32(in.ts, out.ts);
    TEST_ASSERT_EQUAL_UINT16(in.sensorId, out.sensorId);
    TEST_ASSERT_EQUAL_FLOAT(in.value, out.value);
}

void test_codec_reports_truncated_records(void) {
    Measurement in{1, 1762000000u, 3, 21.5f};
    uint8_t buf[MeasurementCodec::MAX_RECORD_SIZE];
    size_t len = MeasurementCodec::encode(in, buf, sizeof(buf));

    for (size_t cut = 0; cut < len; cut++) {
        Measurement out{};
        size_t used = 0;
        TEST_ASSERT_TRUE_MESSAGE(
            MeasurementCodec::decode(buf, cut, &out, &used) == MeasurementCodec::DecodeResult::NeedMore,
            "a record cut at any byte must need more data");
    }
}

void test_codec_rejects_garbage(void) {
    uint8_t garbage[] = {0xff, 0x00, 0x13, 0x37};
    Measurement out{};
    size_t used = 0;
    TEST_ASSERT_TRUE(MeasurementCodec::decode(garbage, sizeof(garbage), &out, &used) ==
                     MeasurementCodec::DecodeResult::Invalid);
}

// --- Store ---

void test_record_assigns_increasing_seq(void) {
    SegmentedMeasurementStore store(*fs);
    TEST_ASSERT_TRUE(store.open());

    uint32_t a = 0, b = 0;
    TEST_ASSERT_TRUE(store.record(1762000000, 1, 20.0f, &a));
    TEST_ASSERT_TRUE(store.record(1762000060, 2, 55.0f, &b));
    TEST_ASSERT_EQUAL_UINT32(1, a);
    TEST_ASSERT_EQUAL_UINT32(2, b);
    TEST_ASSERT_EQUAL_UINT32(2, store.status().pending());

    std::vector<Measurement> all = readAll(store);
    TEST_ASSERT_EQUAL(2, all.size());
    TEST_ASSERT_EQUAL_UINT16(2, all[1].sensorId);
    TEST_ASSERT_EQUAL_FLOAT(55.0f, all[1].value);
}

void test_records_roll_over_into_segments(void) {
    SegmentedMeasurementStore store(*fs, "/data", 10);
    store.open();
    recordMany(store, 25);

    TEST_ASSERT_EQUAL(3, store.segmentCount());
    TEST_ASSERT_TRUE(fs->exists("/data/0000000001.cbor"));
    TEST_ASSERT_TRUE(fs->exists("/data/0000000011.cbor"));
    TEST_ASSERT_TRUE(fs->exists("/data/0000000021.cbor"));
    TEST_ASSERT_EQUAL(25, readAll(store).size());
}

void test_read_from_streams_from_any_seq_with_limit(void) {
    SegmentedMeasurementStore store(*fs, "/data", 10);
    store.open();
    recordMany(store, 25);

    std::vector<Measurement> page = readAll(store, 14, 5);
    TEST_ASSERT_EQUAL(5, page.size());
    TEST_ASSERT_EQUAL_UINT32(14, page.front().seq);
    TEST_ASSERT_EQUAL_UINT32(18, page.back().seq);

    // The visitor can stop the stream early
    size_t visited = store.readFrom(1, SIZE_MAX, [](const Measurement& m) { return m.seq < 3; });
    TEST_ASSERT_EQUAL(3, visited);
}

void test_ack_releases_whole_confirmed_segments_only(void) {
    SegmentedMeasurementStore store(*fs, "/data", 10);
    store.open();
    recordMany(store, 25);

    TEST_ASSERT_TRUE(store.ack(15));
    TEST_ASSERT_EQUAL_UINT32(15, store.status().ackedSeq);
    TEST_ASSERT_EQUAL_UINT32(10, store.status().pending());
    // 1..10 released; 11..20 still has unconfirmed records
    TEST_ASSERT_FALSE(fs->exists("/data/0000000001.cbor"));
    TEST_ASSERT_TRUE(fs->exists("/data/0000000011.cbor"));

    // Confirmed records are not streamed again
    std::vector<Measurement> rest = readAll(store);
    TEST_ASSERT_EQUAL(10, rest.size());
    TEST_ASSERT_EQUAL_UINT32(16, rest.front().seq);
}

void test_ack_of_everything_empties_the_store_and_keeps_counting(void) {
    SegmentedMeasurementStore store(*fs, "/data", 10);
    store.open();
    recordMany(store, 12);

    TEST_ASSERT_TRUE(store.ack(1000));  // clamped to the last recorded seq
    TEST_ASSERT_EQUAL_UINT32(12, store.status().ackedSeq);
    TEST_ASSERT_EQUAL(0, store.segmentCount());

    uint32_t seq = 0;
    store.record(1762000000, 1, 1.0f, &seq);
    TEST_ASSERT_EQUAL_UINT32(13, seq);
}

void test_old_or_repeated_acks_are_ignored(void) {
    SegmentedMeasurementStore store(*fs, "/data", 10);
    store.open();
    recordMany(store, 5);

    store.ack(4);
    TEST_ASSERT_TRUE(store.ack(2));
    TEST_ASSERT_EQUAL_UINT32(4, store.status().ackedSeq);
}

void test_state_survives_a_reboot(void) {
    {
        SegmentedMeasurementStore store(*fs, "/data", 10);
        store.open();
        recordMany(store, 23);
        store.ack(12);
    }

    SegmentedMeasurementStore rebooted(*fs, "/data", 10);
    TEST_ASSERT_TRUE(rebooted.open());
    TEST_ASSERT_EQUAL_UINT32(12, rebooted.status().ackedSeq);
    TEST_ASSERT_EQUAL_UINT32(24, rebooted.status().nextSeq);
    TEST_ASSERT_EQUAL(11, readAll(rebooted).size());
}

void test_next_seq_is_rebuilt_from_segments_without_state(void) {
    {
        SegmentedMeasurementStore store(*fs, "/data", 10);
        store.open();
        recordMany(store, 7);  // never acked: no state file yet
    }
    TEST_ASSERT_FALSE(fs->exists("/data/state.cbor"));

    SegmentedMeasurementStore rebooted(*fs, "/data", 10);
    rebooted.open();
    uint32_t seq = 0;
    rebooted.record(1762000000, 1, 1.0f, &seq);
    TEST_ASSERT_EQUAL_UINT32(8, seq);  // no seq is ever reused
}

void test_power_cut_mid_record_is_ignored_and_never_appended_after(void) {
    {
        SegmentedMeasurementStore store(*fs, "/data", 10);
        store.open();
        recordMany(store, 4);
    }
    fs->cutLastBytes("/data/0000000001.cbor", 3);  // last record half written

    SegmentedMeasurementStore rebooted(*fs, "/data", 10);
    rebooted.open();
    TEST_ASSERT_EQUAL(3, readAll(rebooted).size());

    uint32_t seq = 0;
    TEST_ASSERT_TRUE(rebooted.record(1762000000, 9, 9.0f, &seq));
    TEST_ASSERT_EQUAL_UINT32(4, seq);
    // The new record starts a fresh segment instead of following the damaged bytes
    TEST_ASSERT_TRUE(fs->exists("/data/0000000004.cbor"));

    std::vector<Measurement> all = readAll(rebooted);
    TEST_ASSERT_EQUAL(4, all.size());
    TEST_ASSERT_EQUAL_UINT16(9, all.back().sensorId);
}

void test_reset_between_state_write_and_segment_delete_is_cleaned_on_open(void) {
    {
        SegmentedMeasurementStore store(*fs, "/data", 10);
        store.open();
        recordMany(store, 15);
    }
    // State says 1..10 are confirmed, but the segment is still there (reset before deleting)
    uint8_t buf[32];
    size_t len = MeasurementCodec::encodeState(StoreStatus{16, 10}, buf, sizeof(buf));
    fs->writeAtomic("/data/state.cbor", buf, len);
    fs->files["/data/state.cbor.tmp"] = {1, 2, 3};  // and an unfinished atomic write

    SegmentedMeasurementStore rebooted(*fs, "/data", 10);
    rebooted.open();
    TEST_ASSERT_FALSE(fs->exists("/data/0000000001.cbor"));
    TEST_ASSERT_FALSE(fs->exists("/data/state.cbor.tmp"));
    TEST_ASSERT_EQUAL(5, readAll(rebooted).size());
}

void test_ack_keeps_data_if_state_can_not_be_saved(void) {
    SegmentedMeasurementStore store(*fs, "/data", 10);
    store.open();
    recordMany(store, 15);

    fs->failAtomicWrites = true;
    TEST_ASSERT_FALSE(store.ack(10));
    TEST_ASSERT_EQUAL_UINT32(0, store.status().ackedSeq);
    TEST_ASSERT_TRUE(fs->exists("/data/0000000001.cbor"));
}

void test_failed_write_does_not_consume_a_seq(void) {
    SegmentedMeasurementStore store(*fs, "/data", 10);
    store.open();
    recordMany(store, 2);

    fs->failAppends = true;
    TEST_ASSERT_FALSE(store.record(1762000000, 1, 1.0f));
    fs->failAppends = false;

    uint32_t seq = 0;
    store.record(1762000000, 1, 1.0f, &seq);
    TEST_ASSERT_EQUAL_UINT32(3, seq);
}

void test_memory_use_does_not_depend_on_stored_data(void) {
    // 5000 records spread over many segments are streamed with the fixed read window
    SegmentedMeasurementStore store(*fs, "/data", 256);
    store.open();
    recordMany(store, 5000);

    uint32_t expected = 1;
    bool ordered = true;
    size_t visited = store.readFrom(1, SIZE_MAX, [&](const Measurement& m) {
        ordered = ordered && m.seq == expected++;
        return true;
    });
    TEST_ASSERT_EQUAL(5000, visited);
    TEST_ASSERT_TRUE(ordered);
}

// --- Storage full (D4) and declared gaps (D9) ---

void test_state_keeps_lost_seq_and_reads_the_old_format(void) {
    uint8_t buf[32];
    StoreStatus in{40, 10, 25};
    size_t len = MeasurementCodec::encodeState(in, buf, sizeof(buf));
    StoreStatus out{0, 0, 0};
    TEST_ASSERT_TRUE(MeasurementCodec::decodeState(buf, len, &out));
    TEST_ASSERT_EQUAL_UINT32(25, out.lostSeq);
    TEST_ASSERT_EQUAL_UINT32(15, out.lost());
    TEST_ASSERT_EQUAL_UINT32(26, out.firstKept());

    // Version 1 (before lostSeq): [1, acked, next]
    const uint8_t v1[] = {0x83, 0x01, 0x0A, 0x10};
    out = StoreStatus{0, 0, 99};
    TEST_ASSERT_TRUE(MeasurementCodec::decodeState(v1, sizeof(v1), &out));
    TEST_ASSERT_EQUAL_UINT32(10, out.ackedSeq);
    TEST_ASSERT_EQUAL_UINT32(16, out.nextSeq);
    TEST_ASSERT_EQUAL_UINT32(0, out.lostSeq);
}

void test_full_storage_drops_the_oldest_data_and_remembers_it(void) {
    fs->capacity = 1200;
    SegmentedMeasurementStore store(*fs, "/data", 10, 300);
    TEST_ASSERT_TRUE(store.open());
    recordMany(store, 200);  // far more than fits

    StoreStatus s = store.status();
    TEST_ASSERT_EQUAL_UINT32(201, s.nextSeq);
    TEST_ASSERT_GREATER_THAN(0, s.lostSeq);
    TEST_ASSERT_EQUAL_UINT32(0, s.ackedSeq);
    TEST_ASSERT_TRUE(fs->freeBytes() > 0);

    // The newest measurements are kept, without holes, right after the lost run
    std::vector<Measurement> kept = readAll(store);
    TEST_ASSERT_EQUAL_UINT32(s.lostSeq + 1, kept.front().seq);
    TEST_ASSERT_EQUAL_UINT32(200, kept.back().seq);
    TEST_ASSERT_EQUAL(200 - s.lostSeq, kept.size());

    // Survives a reboot
    SegmentedMeasurementStore rebooted(*fs, "/data", 10, 300);
    TEST_ASSERT_TRUE(rebooted.open());
    TEST_ASSERT_EQUAL_UINT32(s.lostSeq, rebooted.status().lostSeq);
    TEST_ASSERT_EQUAL(kept.size(), readAll(rebooted).size());

    // Once the server confirms past the lost run, it is no longer pending
    TEST_ASSERT_TRUE(rebooted.ack(s.lostSeq));
    TEST_ASSERT_EQUAL_UINT32(0, rebooted.status().lost());
    TEST_ASSERT_EQUAL(kept.size(), rebooted.status().pending());
}

void test_gap_markers_keep_their_place_in_the_sequence(void) {
    SegmentedMeasurementStore store(*fs, "/data", 10);
    store.open();
    TEST_ASSERT_TRUE(store.recordGap(49));  // empty store: 1..49 do not exist
    recordMany(store, 5);                    // 50..54, not confirmed
    TEST_ASSERT_TRUE(store.recordGap(80));   // allowed with unconfirmed data before it
    TEST_ASSERT_TRUE(store.recordGap(70));   // already past: nothing to do
    recordMany(store, 2);                    // 81, 82
    TEST_ASSERT_FALSE(store.record(1700000000, GAP_SENSOR_ID, 1.0f));  // reserved id

    std::vector<Measurement> all = readAll(store);
    TEST_ASSERT_EQUAL(9, all.size());
    TEST_ASSERT_EQUAL_UINT16(GAP_SENSOR_ID, all[0].sensorId);
    TEST_ASSERT_EQUAL_UINT32(1, all[0].ts);  // from
    TEST_ASSERT_EQUAL_UINT32(49, all[0].seq);  // to
    TEST_ASSERT_EQUAL_UINT32(50, all[1].seq);
    TEST_ASSERT_EQUAL_UINT16(GAP_SENSOR_ID, all[6].sensorId);
    TEST_ASSERT_EQUAL_UINT32(55, all[6].ts);
    TEST_ASSERT_EQUAL_UINT32(80, all[6].seq);
    TEST_ASSERT_EQUAL_UINT32(81, all[7].seq);

    // The numbering survives a reboot, also when the last record is a marker
    TEST_ASSERT_TRUE(store.recordGap(99));
    SegmentedMeasurementStore rebooted(*fs, "/data", 10);
    rebooted.open();
    TEST_ASSERT_EQUAL_UINT32(100, rebooted.status().nextSeq);
    TEST_ASSERT_TRUE(rebooted.ack(99));
    TEST_ASSERT_EQUAL_UINT32(0, rebooted.status().pending());
}

int main(int, char**) {
    UNITY_BEGIN();
    RUN_TEST(test_codec_round_trip);
    RUN_TEST(test_codec_reports_truncated_records);
    RUN_TEST(test_codec_rejects_garbage);
    RUN_TEST(test_record_assigns_increasing_seq);
    RUN_TEST(test_records_roll_over_into_segments);
    RUN_TEST(test_read_from_streams_from_any_seq_with_limit);
    RUN_TEST(test_ack_releases_whole_confirmed_segments_only);
    RUN_TEST(test_ack_of_everything_empties_the_store_and_keeps_counting);
    RUN_TEST(test_old_or_repeated_acks_are_ignored);
    RUN_TEST(test_state_survives_a_reboot);
    RUN_TEST(test_next_seq_is_rebuilt_from_segments_without_state);
    RUN_TEST(test_power_cut_mid_record_is_ignored_and_never_appended_after);
    RUN_TEST(test_reset_between_state_write_and_segment_delete_is_cleaned_on_open);
    RUN_TEST(test_ack_keeps_data_if_state_can_not_be_saved);
    RUN_TEST(test_failed_write_does_not_consume_a_seq);
    RUN_TEST(test_memory_use_does_not_depend_on_stored_data);
    RUN_TEST(test_state_keeps_lost_seq_and_reads_the_old_format);
    RUN_TEST(test_full_storage_drops_the_oldest_data_and_remembers_it);
    RUN_TEST(test_gap_markers_keep_their_place_in_the_sequence);
    RUN_TEST(test_sequential_reads_do_not_rescan_the_segment);
    return UNITY_END();
}
