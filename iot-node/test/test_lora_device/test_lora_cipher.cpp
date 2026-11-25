// On-board tests of AES-128-CCM (mbedTLS) against known vectors: the native tests use a
// stand-in cipher, this checks the real one. `pio test -e coap -f test_lora_device`
#include <Arduino.h>
#include <unity.h>
#include "../../src/shared/infrastructure/lora/LoraPacket.h"
#include "../../src/shared/infrastructure/lora/MbedtlsCcmCipher.h"
#include "../../src/shared/infrastructure/lora/NodeReportCodec.h"
// Not used here: built with the ESP32 toolchain so the gateway code is known to compile
#include "../../src/lora_field/usecases/LoraReports.h"
#include "../../src/lora_gateway/usecases/GatewayCustody.h"
#include "../../src/lora_gateway/usecases/GatewayForwarder.h"

void setUp(void) {}
void tearDown(void) {}

// NIST SP 800-38C, appendix C, example 1 (4 byte tag, like the LoRa MIC)
void test_nist_vector(void) {
    const uint8_t key[16] = {0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47,
                             0x48, 0x49, 0x4a, 0x4b, 0x4c, 0x4d, 0x4e, 0x4f};
    const uint8_t nonce[7] = {0x10, 0x11, 0x12, 0x13, 0x14, 0x15, 0x16};
    const uint8_t aad[8] = {0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07};
    const uint8_t plain[4] = {0x20, 0x21, 0x22, 0x23};
    const uint8_t expectedCipher[4] = {0x71, 0x62, 0x01, 0x5b};
    const uint8_t expectedTag[4] = {0x4d, 0xac, 0x25, 0x5d};

    MbedtlsCcmCipher cipher;
    TEST_ASSERT_TRUE(cipher.setKey(key));
    uint8_t out[4], tag[4];
    TEST_ASSERT_TRUE(cipher.seal(nonce, sizeof(nonce), aad, sizeof(aad), plain, sizeof(plain), out, tag));
    TEST_ASSERT_EQUAL_UINT8_ARRAY(expectedCipher, out, 4);
    TEST_ASSERT_EQUAL_UINT8_ARRAY(expectedTag, tag, 4);

    uint8_t back[4];
    TEST_ASSERT_TRUE(cipher.open(nonce, sizeof(nonce), aad, sizeof(aad), out, sizeof(out), tag, back));
    TEST_ASSERT_EQUAL_UINT8_ARRAY(plain, back, 4);
    tag[0] ^= 1;
    TEST_ASSERT_FALSE(cipher.open(nonce, sizeof(nonce), aad, sizeof(aad), out, sizeof(out), tag, back));
}

// Full packet, expected bytes computed independently (Python `cryptography`, AESCCM)
void test_packet_vector(void) {
    uint8_t key[16];
    for (int i = 0; i < 16; i++) key[i] = i;
    MbedtlsCcmCipher cipher;
    TEST_ASSERT_TRUE(cipher.setKey(key));

    LoraPacket::Header header;
    header.type = LoraPacket::TYPE_ACK;
    const uint8_t mac[6] = {0x02, 0x00, 0x00, 0x00, 0x00, 0xe1};
    memcpy(header.mac, mac, 6);
    header.counter = 1;
    header.epoch = 0x0102;
    const uint8_t payload[2] = {0x01, 0xff};

    uint8_t packet[LoraPacket::MAX_SIZE];
    size_t len = LoraPacket::seal(cipher, header, payload, sizeof(payload), packet, sizeof(packet));
    const uint8_t expected[] = {0x01, 0x02, 0x02, 0x00, 0x00, 0x00, 0x00, 0xe1, 0x01, 0x00,
                                0x00, 0x00, 0x02, 0x01, 0x3f, 0x24, 0x0b, 0xf2, 0x6a, 0x26};
    TEST_ASSERT_EQUAL(sizeof(expected), len);
    TEST_ASSERT_EQUAL_UINT8_ARRAY(expected, packet, len);

    LoraPacket::Header received;
    uint8_t out[LoraPacket::MAX_PAYLOAD];
    size_t outLen = 0;
    TEST_ASSERT_TRUE(LoraPacket::open(cipher, packet, len, &received, out, sizeof(out), &outLen) ==
                     LoraPacket::Status::Ok);
    TEST_ASSERT_EQUAL_UINT8_ARRAY(payload, out, sizeof(payload));
}

void test_without_key_nothing_is_sealed(void) {
    MbedtlsCcmCipher cipher;
    LoraPacket::Header header;
    uint8_t payload[1] = {0}, packet[LoraPacket::MAX_SIZE];
    TEST_ASSERT_EQUAL(0, LoraPacket::seal(cipher, header, payload, 1, packet, sizeof(packet)));
}

// The gateway builds JSON with snprintf: check the ESP32 libc formats 64 bit and float values
void test_report_json_on_the_board(void) {
    const uint8_t mac[6] = {0x02, 0x00, 0x00, 0x00, 0x00, 0xA1};
    const uint8_t gw[6] = {0xB4, 0xBF, 0xE9, 0x04, 0xE6, 0xC4};
    NodeReportCodec::Status s;
    s.clock = 1762164450;
    s.clockValid = true;
    s.batteryMv = 3912;
    s.batteryPercent = 69;
    s.nextSeq = 1201;
    s.ackedSeq = 1000;
    s.freeBytes = 2097152;
    s.totalBytes = 2228224;
    s.failedWrites = 1;
    s.dropped = 2;
    s.bootCount = 96;
    s.awakeSeconds = 153;
    s.resetReason = 8;
    TEST_ASSERT_EQUAL_STRING(
        "{\"mc\":\"02:00:00:00:00:A1\",\"v\":\"lora_field\",\"gw\":\"B4:BF:E9:04:E6:C4\","
        "\"c\":{\"t\":1762164450,\"v\":true},\"b\":{\"mv\":3912,\"p\":69},"
        "\"st\":{\"n\":1201,\"a\":1000,\"pd\":200,\"f\":2097152,\"tt\":2228224,\"fw\":1,\"dr\":2},"
        "\"pw\":{\"bc\":96,\"aw\":153000,\"rr\":8,\"lp\":false}}",
        NodeReportCodec::statusJson(mac, gw, s).c_str());

    NodeReportCodec::Sensor sensors[] = {{1, "temperature", 0.0806f}};
    uint8_t payload[64];
    size_t next = 0;
    size_t len = NodeReportCodec::encodeSensors(sensors, 1, 0, payload, sizeof(payload), &next);
    TEST_ASSERT_EQUAL_STRING("{\"mc\":\"02:00:00:00:00:A1\",\"d\":[{\"i\":1,\"t\":\"temperature\",\"pr\":0.0806}]}",
                             NodeReportCodec::sensorsJson(mac, payload, len).c_str());
}

void setup() {
    delay(2000);
    UNITY_BEGIN();
    RUN_TEST(test_nist_vector);
    RUN_TEST(test_packet_vector);
    RUN_TEST(test_without_key_nothing_is_sealed);
    RUN_TEST(test_report_json_on_the_board);
    UNITY_END();
}

void loop() {}
