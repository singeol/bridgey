/* Development probe for the Samsung 04e8:6864 USB tethering profile.
 * The phone's DHCP offer verifies both USB data directions without installing
 * a network interface or requesting a lease. See docs/usb-tethering.md.
 */
#include "rndis-usb.h"
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint16_t be16(const uint8_t *p) {
    return ((uint16_t)p[0] << 8) | p[1];
}

static void put16be(uint8_t *p, uint16_t value) {
    p[0] = (uint8_t)(value >> 8);
    p[1] = (uint8_t)value;
}

static size_t discover_packet(uint8_t *packet, size_t capacity, const uint8_t mac[6], const uint8_t xid[4]) {
    enum { DHCP_SIZE = 300, UDP_SIZE = 8 + DHCP_SIZE, IP_SIZE = 20 + UDP_SIZE, FRAME_SIZE = 14 + IP_SIZE };
    uint8_t eth[FRAME_SIZE] = {0};
    uint8_t *ip = eth + 14, *udp = ip + 20, *dhcp = udp + 8;
    memset(eth, 0xff, 6);
    memcpy(eth + 6, mac, 6);
    put16be(eth + 12, 0x0800);
    ip[0] = 0x45;
    put16be(ip + 2, IP_SIZE);
    ip[8] = 64;
    ip[9] = 17;
    memset(ip + 16, 0xff, 4);
    uint32_t sum = 0;
    for (int i = 0; i < 20; i += 2) sum += be16(ip + i);
    while (sum >> 16) sum = (sum & 0xffff) + (sum >> 16);
    put16be(ip + 10, (uint16_t)~sum);
    put16be(udp, 68);
    put16be(udp + 2, 67);
    put16be(udp + 4, UDP_SIZE);

    dhcp[0] = 1; /* BOOTREQUEST, Ethernet, six-byte MAC */
    dhcp[1] = 1;
    dhcp[2] = 6;
    memcpy(dhcp + 4, xid, 4);
    dhcp[10] = 0x80; /* broadcast reply */
    memcpy(dhcp + 28, mac, 6);
    const uint8_t options[] = {99, 130, 83, 99, 53, 1, 1, 255};
    memcpy(dhcp + 236, options, sizeof(options));
    return rndis_encode_packet(packet, capacity, eth, sizeof(eth));
}

static bool is_offer(const uint8_t *eth, size_t length, const uint8_t mac[6], const uint8_t xid[4]) {
    if (length < 14 + 20 || be16(eth + 12) != 0x0800) return false;
    const uint8_t *ip = eth + 14;
    size_t ihl = (ip[0] & 15) * 4, ip_size = be16(ip + 2);
    if ((ip[0] >> 4) != 4 || ihl < 20 || ip[9] != 17 || (be16(ip + 6) & 0x3fff) ||
        ip_size > length - 14 || ip_size < ihl + 8) return false;
    const uint8_t *udp = ip + ihl;
    size_t udp_size = be16(udp + 4);
    if (be16(udp) != 67 || be16(udp + 2) != 68 || udp_size < 8 + 240 || udp_size > ip_size - ihl) return false;
    const uint8_t *dhcp = udp + 8;
    if (dhcp[0] != 2 || dhcp[1] != 1 || dhcp[2] != 6 || memcmp(dhcp + 4, xid, 4) ||
        memcmp(dhcp + 28, mac, 6) || !rndis_read_le32(dhcp + 16) || memcmp(dhcp + 236, "\x63\x82\x53\x63", 4)) return false;
    size_t size = udp_size - 8;
    for (size_t i = 240; i < size;) {
        uint8_t code = dhcp[i++];
        if (code == 0) continue;
        if (code == 255 || i == size) break;
        uint8_t len = dhcp[i++];
        if (len > size - i) break;
        if (code == 53) return len == 1 && dhcp[i] == 2;
        i += len;
    }
    return false;
}

static bool contains_offer(const uint8_t *p, size_t length, const uint8_t mac[6], const uint8_t xid[4]) {
    while (length > 0) {
        const uint8_t *frame;
        size_t frame_size;
        size_t consumed = rndis_decode_packet(p, length, &frame, &frame_size);
        if (!consumed) return false;
        if (is_offer(frame, frame_size, mac, xid)) return true;
        p += consumed;
        length -= consumed;
    }
    return false;
}

static bool check_dhcp(struct modem *m, const uint8_t mac[6], uint32_t max_out, void *context) {
    (void)context;
    uint8_t xid[4];
    arc4random_buf(xid, sizeof(xid));
    puts("RNDIS initialized for Ethernet.");
    uint8_t request[512] = {0}, receive[RNDIS_BUFFER_SIZE];
    size_t request_size = discover_packet(request, sizeof(request), mac, xid);
    if (!request_size || request_size > max_out) return false;
    for (int retry = 0; retry < 2; retry++) {
        int sent = 0;
        int r = libusb_bulk_transfer(m->usb, m->bulk_out, request, (int)request_size, &sent, CONTROL_TIMEOUT);
        if (!usb_ok("Send DHCPDISCOVER over USB", r) || sent != (int)request_size) return false;
        puts("Sent DHCPDISCOVER over the RNDIS bulk endpoint.");
        for (int read = 0; read < 16; read++) {
            int used = 0;
            r = libusb_bulk_transfer(m->usb, m->bulk_in, receive, sizeof(receive), &used, 1800);
            if (r == LIBUSB_ERROR_TIMEOUT && !used) break;
            if (r != LIBUSB_ERROR_TIMEOUT && !usb_ok("Receive USB Ethernet frames", r)) return false;
            if (contains_offer(receive, (size_t)used, mac, xid)) return true;
        }
    }
    fprintf(stderr, "No matching DHCPOFFER received from the phone.\n");
    return false;
}

int main(void) {
    if (!rndis_with_modem(0x09, check_dhcp, NULL)) return 1;
    puts("Received matching DHCPOFFER over USB. No lease requested.");
    return 0;
}
