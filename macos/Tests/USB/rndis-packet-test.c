#include "../../USB/rndis-packet.h"
#include <assert.h>
#include <stdio.h>

static void test_encode_and_decode_frame(void) {
    uint8_t frame[1514];
    for (size_t i = 0; i < sizeof(frame); i++) frame[i] = (uint8_t)i;
    uint8_t packet[44 + sizeof(frame)];
    memset(packet, 0xff, sizeof(packet));
    assert(rndis_encode_packet(packet, sizeof(packet) - 1, frame, sizeof(frame)) == 0);
    assert(rndis_encode_packet(packet, sizeof(packet), frame, sizeof(frame)) == sizeof(packet));

    /* A 1514-byte frame uses MessageLength 1558 and DataOffset 36. */
    const uint8_t expected_header[44] = {1, 0, 0, 0, 0x16, 0x06, 0, 0, 36, 0, 0, 0, 0xea, 0x05};
    assert(memcmp(packet, expected_header, sizeof(expected_header)) == 0);
    const uint8_t *decoded;
    size_t length;
    assert(rndis_decode_packet(packet, sizeof(packet), &decoded, &length) == sizeof(packet));
    assert(length == sizeof(frame) && memcmp(decoded, frame, length) == 0);
}

static void test_padded_usb_transfer(void) {
    /* First message has four bytes before its Ethernet header and four after the frame.
     * The second message starts at offset 112 and carries a different EtherType. */
    const uint8_t transfer[216] = {
        [0] = 1, [4] = 112, [8] = 40, [12] = 60, [60] = 0x08, [61] = 0x06,
        [112] = 1, [116] = 104, [120] = 36, [124] = 60, [168] = 0x86, [169] = 0xdd
    };
    const uint8_t *frame;
    size_t length;
    size_t consumed = rndis_decode_packet(transfer, sizeof(transfer), &frame, &length);
    assert(consumed == 112 && frame == transfer + 48 && length == 60);
    assert(frame[12] == 0x08 && frame[13] == 0x06);
    assert(rndis_decode_packet(transfer + consumed, sizeof(transfer) - consumed, &frame, &length) == 104);
    assert(frame == transfer + 156 && length == 60 && frame[12] == 0x86 && frame[13] == 0xdd);
}

static void test_incomplete_packets(void) {
    uint8_t packet[58] = {1, 0, 0, 0, 58, 0, 0, 0, 36, 0, 0, 0, 14};
    const uint8_t *frame;
    size_t length;
    for (size_t available = 0; available < sizeof(packet); available++) {
        assert(rndis_decode_packet(packet, available, &frame, &length) == 0);
        assert(frame == NULL && length == 0);
    }
    packet[8] = 40;
    assert(rndis_decode_packet(packet, sizeof(packet), &frame, &length) == 0);
    packet[8] = 36;
    packet[12] = 13;
    assert(rndis_decode_packet(packet, sizeof(packet), &frame, &length) == 0);
}

int main(void) {
    test_encode_and_decode_frame();
    test_padded_usb_transfer();
    test_incomplete_packets();
    puts("RNDIS packet tests passed.");
    return 0;
}
