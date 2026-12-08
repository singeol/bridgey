#ifndef BRIDGEY_RNDIS_PACKET_H
#define BRIDGEY_RNDIS_PACKET_H

#include <stddef.h>
#include <stdint.h>
#include <string.h>

enum { RNDIS_PACKET_MSG = 1, RNDIS_PACKET_HEADER_SIZE = 44, RNDIS_ETHERNET_HEADER_SIZE = 14 };

static inline uint32_t rndis_read_le32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static inline void rndis_write_le32(uint8_t *p, uint32_t value) {
    for (unsigned i = 0; i < 4; i++) p[i] = (uint8_t)(value >> (8 * i));
}

/* Encode one Ethernet frame for the USB bulk OUT endpoint. Returns the message size, or zero. */
static inline size_t rndis_encode_packet(uint8_t *message, size_t capacity, const uint8_t *frame, size_t frame_size) {
    if (frame_size < RNDIS_ETHERNET_HEADER_SIZE || capacity < RNDIS_PACKET_HEADER_SIZE ||
        frame_size > capacity - RNDIS_PACKET_HEADER_SIZE || frame_size > UINT32_MAX - RNDIS_PACKET_HEADER_SIZE)
        return 0;

    size_t message_size = RNDIS_PACKET_HEADER_SIZE + frame_size;
    memmove(message + RNDIS_PACKET_HEADER_SIZE, frame, frame_size);
    memset(message, 0, RNDIS_PACKET_HEADER_SIZE);
    rndis_write_le32(message, RNDIS_PACKET_MSG);
    rndis_write_le32(message + 4, (uint32_t)message_size);
    rndis_write_le32(message + 8, RNDIS_PACKET_HEADER_SIZE - 8);
    rndis_write_le32(message + 12, (uint32_t)frame_size);
    return message_size;
}

/* The returned Ethernet view borrows the USB buffer. Advance by the return value
 * (including RNDIS padding) for the next message. Zero means no complete packet. */
static inline size_t rndis_decode_packet(const uint8_t *message, size_t available,
                                         const uint8_t **frame, size_t *frame_size) {
    *frame = NULL;
    *frame_size = 0;
    if (available < RNDIS_PACKET_HEADER_SIZE || rndis_read_le32(message) != RNDIS_PACKET_MSG) return 0;

    uint32_t message_size = rndis_read_le32(message + 4);
    uint32_t offset = rndis_read_le32(message + 8); /* Relative to the DataOffset field itself. */
    uint32_t length = rndis_read_le32(message + 12);
    if (message_size < RNDIS_PACKET_HEADER_SIZE || message_size > available ||
        offset < RNDIS_PACKET_HEADER_SIZE - 8 || offset % 4 != 0 || offset > message_size - 8 ||
        length < RNDIS_ETHERNET_HEADER_SIZE || length > message_size - 8 - offset)
        return 0;

    *frame = message + 8 + offset;
    *frame_size = length;
    return message_size;
}

#endif
