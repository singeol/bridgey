#ifndef BRIDGEY_RNDIS_USB_H
#define BRIDGEY_RNDIS_USB_H

#include "../USB/rndis-session.h"
#include <libusb.h>

struct modem {
    libusb_device_handle *usb;
    uint8_t control, data, notify, bulk_in, bulk_out;
};

enum { CONTROL_TIMEOUT = 1500 };
bool usb_ok(const char *action, int result);
typedef bool (*rndis_usb_task)(struct modem *, const uint8_t mac[6], uint32_t max_out, void *context);
bool rndis_with_modem(uint32_t packet_filter, rndis_usb_task task, void *context);
#endif
