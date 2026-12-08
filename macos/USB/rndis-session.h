#ifndef BRIDGEY_RNDIS_SESSION_H
#define BRIDGEY_RNDIS_SESSION_H

#include "rndis-packet.h"
#include <stdbool.h>

/* One control transaction at a time. receive waits for a response-available
 * notification and returns the encapsulated message length (zero on error). */
struct rndis_control {
    void *context;
    bool (*send)(void *, uint8_t *, uint16_t);
    size_t (*receive)(void *, uint8_t *, uint16_t);
};

enum { RNDIS_BUFFER_SIZE = 16384, RNDIS_CONTROL_SIZE = 1024 };

static inline size_t rndis_command(const struct rndis_control *io, uint8_t *request,
                                   uint16_t length, uint8_t *reply) {
    if (!io->send(io->context, request, length)) return 0;
    for (unsigned i = 0; i < 4; i++) {
        size_t used = io->receive(io->context, reply, RNDIS_CONTROL_SIZE);
        if (!used || used > RNDIS_CONTROL_SIZE) return 0;
        if (used < 16 || rndis_read_le32(reply) != (rndis_read_le32(request) | UINT32_C(0x80000000)) ||
            rndis_read_le32(reply + 8) != rndis_read_le32(request + 8)) continue;
        uint32_t size = rndis_read_le32(reply + 4);
        return size >= 16 && size <= used && rndis_read_le32(reply + 12) == 0 ? size : 0;
    }
    return 0;
}

static inline bool rndis_start_session(const struct rndis_control *io, uint32_t packet_filter,
                                      uint8_t mac[6], uint32_t *max_out) {
    uint8_t init[24] = {0}, query[28] = {0}, filter[32] = {0}, reply[RNDIS_CONTROL_SIZE];
    rndis_write_le32(init, 2); /* REMOTE_NDIS_INITIALIZE_MSG */
    rndis_write_le32(init + 4, sizeof(init));
    rndis_write_le32(init + 8, 1);
    rndis_write_le32(init + 12, 1);
    rndis_write_le32(init + 20, RNDIS_BUFFER_SIZE);
    if (rndis_command(io, init, sizeof(init), reply) < 52 || rndis_read_le32(reply + 16) != 1 ||
        rndis_read_le32(reply + 28) != 0) return false; /* 802.3 medium */
    *max_out = rndis_read_le32(reply + 36);
    if (*max_out < RNDIS_PACKET_HEADER_SIZE + RNDIS_ETHERNET_HEADER_SIZE) return false;

    rndis_write_le32(query, 4); /* REMOTE_NDIS_QUERY_MSG */
    rndis_write_le32(query + 4, sizeof(query));
    rndis_write_le32(query + 8, 2);
    rndis_write_le32(query + 12, 0x01010102); /* OID_802_3_CURRENT_ADDRESS */
    rndis_write_le32(query + 20, 20);
    size_t size = rndis_command(io, query, sizeof(query), reply);
    if (size < 24 || rndis_read_le32(reply + 16) != 6) return false;
    uint32_t offset = rndis_read_le32(reply + 20);
    if (offset < 16 || offset > size - 14) return false;
    memcpy(mac, reply + 8 + offset, 6);

    rndis_write_le32(filter, 5); /* REMOTE_NDIS_SET_MSG */
    rndis_write_le32(filter + 4, sizeof(filter));
    rndis_write_le32(filter + 8, 3);
    rndis_write_le32(filter + 12, 0x0001010e); /* OID_GEN_CURRENT_PACKET_FILTER */
    rndis_write_le32(filter + 16, 4);
    rndis_write_le32(filter + 20, 20);
    rndis_write_le32(filter + 28, packet_filter);
    return rndis_command(io, filter, sizeof(filter), reply) >= 16;
}

static inline bool rndis_end_session(const struct rndis_control *io) {
    uint8_t halt[12] = {0};
    rndis_write_le32(halt, 3); /* REMOTE_NDIS_HALT_MSG */
    rndis_write_le32(halt + 4, sizeof(halt));
    rndis_write_le32(halt + 8, 4);
    return io->send(io->context, halt, sizeof(halt));
}
#endif
