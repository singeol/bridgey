/* Development probe for the Samsung 04e8:6864 USB tethering profile.
 * The phone's DHCP offer verifies both USB data directions without installing
 * a network interface or requesting a lease. See docs/usb-tethering.md.
 */
#include <libusb.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
    RNDIS_PACKET = 1, RNDIS_INITIALIZE = 2, RNDIS_HALT = 3, RNDIS_QUERY = 4,
    RNDIS_SET = 5, RNDIS_HEADER = 44, MAX_TRANSFER = 16384, CONTROL_TIMEOUT = 1500
};

struct modem {
    libusb_device_handle *usb;
    uint8_t control, data, notify, bulk_in, bulk_out;
};

static uint32_t le32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static void put32(uint8_t *p, uint32_t value) {
    for (unsigned i = 0; i < 4; i++) p[i] = (uint8_t)(value >> (8 * i));
}

static uint16_t be16(const uint8_t *p) {
    return ((uint16_t)p[0] << 8) | p[1];
}

static void put16be(uint8_t *p, uint16_t value) {
    p[0] = (uint8_t)(value >> 8);
    p[1] = (uint8_t)value;
}

static bool usb_ok(const char *action, int result) {
    if (result >= 0) return true;
    fprintf(stderr, "%s: %s\n", action, libusb_strerror(result));
    return false;
}

static bool find_modem(libusb_context *ctx, struct modem *m) {
    libusb_device **list = NULL, *phone = NULL;
    ssize_t count = libusb_get_device_list(ctx, &list);
    if (count < 0) return usb_ok("Enumerate USB devices", (int)count);
    for (ssize_t i = 0; i < count; i++) {
        struct libusb_device_descriptor d;
        if (libusb_get_device_descriptor(list[i], &d) || d.idVendor != 0x04e8 || d.idProduct != 0x6864) continue;
        if (phone) {
            fprintf(stderr, "Connect a single Samsung USB modem for this probe.\n");
            libusb_free_device_list(list, 1);
            return false;
        }
        phone = list[i];
    }
    bool ready = false;
    struct libusb_config_descriptor *cfg = NULL;
    if (!phone) {
        fprintf(stderr, "Samsung 04e8:6864 was not detected. Check the cable and USB tethering switch.\n");
    } else if (usb_ok("Read active configuration", libusb_get_active_config_descriptor(phone, &cfg))) {
        for (int i = 0; i < cfg->bNumInterfaces; i++) {
            const struct libusb_interface *iface = &cfg->interface[i];
            if (iface->num_altsetting != 1) continue;
            const struct libusb_interface_descriptor *d = &iface->altsetting[0];
            bool control = d->bInterfaceNumber == 0 && d->bInterfaceClass == 0xe0 &&
                           d->bInterfaceSubClass == 1 && d->bInterfaceProtocol == 3;
            bool data = d->bInterfaceNumber == 1 && d->bInterfaceClass == 0x0a &&
                        d->bInterfaceSubClass == 0 && d->bInterfaceProtocol == 0;
            for (int j = 0; j < d->bNumEndpoints; j++) {
                const struct libusb_endpoint_descriptor *ep = &d->endpoint[j];
                uint8_t type = ep->bmAttributes & LIBUSB_TRANSFER_TYPE_MASK;
                bool input = (ep->bEndpointAddress & LIBUSB_ENDPOINT_IN) != 0;
                if (control && input && type == LIBUSB_TRANSFER_TYPE_INTERRUPT) {
                    m->control = d->bInterfaceNumber;
                    m->notify = ep->bEndpointAddress;
                } else if (data && type == LIBUSB_TRANSFER_TYPE_BULK) {
                    m->data = d->bInterfaceNumber;
                    if (input) m->bulk_in = ep->bEndpointAddress;
                    else m->bulk_out = ep->bEndpointAddress;
                }
            }
        }
        if (m->notify && m->bulk_in && m->bulk_out) ready = usb_ok("Open modem", libusb_open(phone, &m->usb));
        else fprintf(stderr, "The active configuration does not match the supported RNDIS profile.\n");
        libusb_free_config_descriptor(cfg);
    }
    libusb_free_device_list(list, 1);
    return ready;
}

static bool control_out(struct modem *m, uint8_t *request, uint16_t length) {
    int n = libusb_control_transfer(m->usb, 0x21, 0, 0, m->control, request, length, CONTROL_TIMEOUT);
    return usb_ok("Send encapsulated command", n) && n == length;
}

/* Return the validated RNDIS message length, or zero on failure. */
static size_t exchange(struct modem *m, uint8_t *request, uint16_t length, uint8_t reply[1024]) {
    if (!control_out(m, request, length)) return 0;
    for (int attempt = 0; attempt < 4; attempt++) {
        uint8_t note[8];
        int used = 0;
        int r = libusb_interrupt_transfer(m->usb, m->notify, note, sizeof(note), &used, CONTROL_TIMEOUT);
        if (!usb_ok("Wait for control notification", r)) return 0;
        if (used != 8 || le32(note) != 1) continue;
        int n = libusb_control_transfer(m->usb, 0xa1, 1, 0, m->control, reply, 1024, CONTROL_TIMEOUT);
        if (!usb_ok("Read encapsulated response", n)) return 0;
        if (n < 16 || le32(reply) != (le32(request) | UINT32_C(0x80000000)) ||
            le32(reply + 8) != le32(request + 8)) continue;
        uint32_t size = le32(reply + 4);
        if (size >= 16 && size <= (uint32_t)n && le32(reply + 12) == 0) return size;
        break;
    }
    fprintf(stderr, "No successful matching RNDIS completion for command %u.\n", le32(request));
    return 0;
}

static int discover_frame(uint8_t *packet, const uint8_t mac[6], const uint8_t xid[4]) {
    enum { DHCP_SIZE = 300, UDP_SIZE = 8 + DHCP_SIZE, IP_SIZE = 20 + UDP_SIZE, FRAME_SIZE = 14 + IP_SIZE };
    put32(packet, RNDIS_PACKET);
    put32(packet + 4, RNDIS_HEADER + FRAME_SIZE);
    put32(packet + 8, RNDIS_HEADER - 8);
    put32(packet + 12, FRAME_SIZE);

    uint8_t *eth = packet + RNDIS_HEADER, *ip = eth + 14, *udp = ip + 20, *dhcp = udp + 8;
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
    return RNDIS_HEADER + FRAME_SIZE;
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
        memcmp(dhcp + 28, mac, 6) || !le32(dhcp + 16) || memcmp(dhcp + 236, "\x63\x82\x53\x63", 4)) return false;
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
    while (length >= RNDIS_HEADER) {
        uint32_t msg = le32(p + 4), offset = le32(p + 8), size = le32(p + 12);
        if (le32(p) != RNDIS_PACKET || msg < RNDIS_HEADER || msg > length ||
            offset < RNDIS_HEADER - 8 || offset > msg - 8 || size > msg - 8 - offset) return false;
        if (is_offer(p + 8 + offset, size, mac, xid)) return true;
        p += msg;
        length -= msg;
    }
    return false;
}

static bool check_dhcp(struct modem *m, uint32_t max_out) {
    uint8_t query[28] = {0}, reply[1024];
    put32(query, RNDIS_QUERY);
    put32(query + 4, sizeof(query));
    put32(query + 8, 2);
    put32(query + 12, 0x01010102); /* OID_802_3_CURRENT_ADDRESS */
    put32(query + 20, 20);
    size_t n = exchange(m, query, sizeof(query), reply);
    if (n < 24 || le32(reply + 16) != 6) return false;
    uint32_t offset = le32(reply + 20);
    if (offset < 16 || offset > n - 14) return false;
    uint8_t mac[6], xid[4];
    memcpy(mac, reply + 8 + offset, 6);
    arc4random_buf(xid, sizeof(xid));

    uint8_t filter[32] = {0};
    put32(filter, RNDIS_SET);
    put32(filter + 4, sizeof(filter));
    put32(filter + 8, 3);
    put32(filter + 12, 0x0001010e); /* OID_GEN_CURRENT_PACKET_FILTER */
    put32(filter + 16, 4);
    put32(filter + 20, 20);
    put32(filter + 28, 0x09); /* directed and broadcast */
    if (!exchange(m, filter, sizeof(filter), reply)) return false;
    uint8_t request[512] = {0}, receive[MAX_TRANSFER];
    int request_size = discover_frame(request, mac, xid);
    if ((uint32_t)request_size > max_out) return false;
    for (int retry = 0; retry < 2; retry++) {
        int sent = 0;
        int r = libusb_bulk_transfer(m->usb, m->bulk_out, request, request_size, &sent, CONTROL_TIMEOUT);
        if (!usb_ok("Send DHCPDISCOVER over USB", r) || sent != request_size) return false;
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

static bool probe(struct modem *m) {
    uint8_t init[24] = {0}, reply[1024];
    put32(init, RNDIS_INITIALIZE);
    put32(init + 4, sizeof(init));
    put32(init + 8, 1);
    put32(init + 12, 1);
    put32(init + 20, MAX_TRANSFER);
    size_t n = exchange(m, init, sizeof(init), reply);
    bool success = false;
    if (n >= 52 && le32(reply + 16) == 1 && le32(reply + 28) == 0) {
        puts("RNDIS initialized for Ethernet.");
        success = check_dhcp(m, le32(reply + 36));
    }
    uint8_t halt[12] = {0};
    put32(halt, RNDIS_HALT);
    put32(halt + 4, sizeof(halt));
    put32(halt + 8, 4);
    return control_out(m, halt, sizeof(halt)) && success;
}

int main(void) {
    libusb_context *ctx = NULL;
    if (!usb_ok("Initialize libusb", libusb_init(&ctx))) return 1;
    struct modem m = {0};
    bool success = false;
    if (find_modem(ctx, &m)) {
        if (usb_ok("Claim control interface", libusb_claim_interface(m.usb, m.control))) {
            if (usb_ok("Claim data interface", libusb_claim_interface(m.usb, m.data))) {
                success = probe(&m);
                libusb_release_interface(m.usb, m.data);
            }
            libusb_release_interface(m.usb, m.control);
        }
        libusb_close(m.usb);
    }
    libusb_exit(ctx);
    if (success) puts("Received matching DHCPOFFER over USB. No lease requested.");
    return success ? 0 : 1;
}
