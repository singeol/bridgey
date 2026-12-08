#include "../../USB/rndis-session.h"
#include <assert.h>
#include <stdio.h>

enum fault { HEALTHY, WRONG_ID, SMALL_INIT, SHORT_MAC, BAD_OFFSET, SET_FAILED };

struct fixture {
    enum fault fault;
    uint32_t type, id;
    unsigned sends, reads;
    bool halted;
};

static const uint8_t test_mac[6] = {2, 1, 2, 3, 4, 5};

static bool send_request(void *arg, uint8_t *request, uint16_t length) {
    struct fixture *f = arg;
    f->type = rndis_read_le32(request);
    f->id = rndis_read_le32(request + 8);
    assert(rndis_read_le32(request + 4) == length);
    f->sends++;
    switch (f->type) {
    case 2:
        assert(length == 24 && rndis_read_le32(request + 20) == RNDIS_BUFFER_SIZE);
        break;
    case 4:
        assert(length == 28 && rndis_read_le32(request + 12) == 0x01010102);
        break;
    case 5:
        assert(length == 32 && rndis_read_le32(request + 28) == 0x0d);
        break;
    case 3:
        assert(length == 12);
        f->halted = true;
        break;
    default: assert(false);
    }
    return true;
}

static size_t read_reply(void *arg, uint8_t *reply, uint16_t capacity) {
    struct fixture *f = arg;
    size_t size = 16;
    memset(reply, 0, capacity);
    rndis_write_le32(reply, f->type | UINT32_C(0x80000000));
    /* A stale completion is allowed before the matching one. */
    rndis_write_le32(reply + 8, f->fault == WRONG_ID || f->reads++ == 0 ? 99 : f->id);
    switch (f->type) {
    case 2:
        size = f->fault == SMALL_INIT ? 48 : 52;
        rndis_write_le32(reply + 16, 1);
        rndis_write_le32(reply + 36, 4096);
        break;
    case 4:
        size = 30;
        rndis_write_le32(reply + 16, f->fault == SHORT_MAC ? 5 : 6);
        rndis_write_le32(reply + 20, f->fault == BAD_OFFSET ? UINT32_MAX : 16);
        memcpy(reply + 24, test_mac, 6);
        break;
    case 5:
        if (f->fault == SET_FAILED) rndis_write_le32(reply + 12, 1);
        break;
    }
    rndis_write_le32(reply + 4, (uint32_t)size);
    return size;
}

int main(void) {
    for (enum fault fault = HEALTHY; fault <= SET_FAILED; fault++) {
        struct fixture f = {.fault = fault};
        struct rndis_control io = {&f, send_request, read_reply};
        uint8_t mac[6] = {0};
        uint32_t max_out = 0;
        assert(rndis_start_session(&io, 0x0d, mac, &max_out) == (fault == HEALTHY));
        if (fault == HEALTHY) {
            assert(f.sends == 3 && f.reads == 4 && max_out == 4096);
            assert(!memcmp(mac, test_mac, 6));
        }
        assert(rndis_end_session(&io) && f.halted);
    }
    puts("RNDIS session tests passed.");
    return 0;
}
