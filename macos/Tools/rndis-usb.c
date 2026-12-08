#include "rndis-usb.h"
#include <stdio.h>

bool usb_ok(const char *action, int result) {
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

static bool control_out(void *context, uint8_t *request, uint16_t length) {
    struct modem *m = context;
    int n = libusb_control_transfer(m->usb, 0x21, 0, 0, m->control, request, length, CONTROL_TIMEOUT);
    return usb_ok("Send encapsulated command", n) && n == length;
}

static size_t control_in(void *context, uint8_t *reply, uint16_t capacity) {
    struct modem *m = context;
    for (int attempt = 0; attempt < 4; attempt++) {
        uint8_t note[8];
        int used = 0;
        int r = libusb_interrupt_transfer(m->usb, m->notify, note, sizeof(note), &used, CONTROL_TIMEOUT);
        if (!usb_ok("Wait for control notification", r)) return 0;
        if (used != 8 || rndis_read_le32(note) != 1) continue;
        int n = libusb_control_transfer(m->usb, 0xa1, 1, 0, m->control, reply, capacity, CONTROL_TIMEOUT);
        return usb_ok("Read encapsulated response", n) ? (size_t)n : 0;
    }
    return 0;
}

bool rndis_with_modem(uint32_t packet_filter, rndis_usb_task task, void *context) {
    libusb_context *ctx = NULL;
    if (!usb_ok("Initialize libusb", libusb_init(&ctx))) return false;
    struct modem m = {0};
    bool success = false;
    if (find_modem(ctx, &m)) {
        if (usb_ok("Claim control interface", libusb_claim_interface(m.usb, m.control))) {
            if (usb_ok("Claim data interface", libusb_claim_interface(m.usb, m.data))) {
                const struct rndis_control io = {&m, control_out, control_in};
                uint8_t mac[6];
                uint32_t max_out = 0;
                if (rndis_start_session(&io, packet_filter, mac, &max_out)) {
                    success = task(&m, mac, max_out, context);
                } else {
                    fprintf(stderr, "Could not initialize the RNDIS Ethernet session.\n");
                }
                success = rndis_end_session(&io) && success;
                libusb_release_interface(m.usb, m.data);
            }
            libusb_release_interface(m.usb, m.control);
        }
        libusb_close(m.usb);
    }
    libusb_exit(ctx);
    return success;
}
