#ifndef BRIDGEY_DRIVERKIT_RNDIS_LINK_HPP
#define BRIDGEY_DRIVERKIT_RNDIS_LINK_HPP

#include <DriverKit/IOBufferMemoryDescriptor.h>
#include <USBDriverKit/USBDriverKit.h>
#include "../rndis-session.h"

/* USB transport for a network driver matched to the Samsung RNDIS control
 * interface. Call from a serial I/O queue. Frame views expire on return
 * from the callback. close() also handles partial startup and unplugging. */
class RNDISLink {
public:
    RNDISLink() = default;
    RNDISLink(const RNDISLink &) = delete;
    RNDISLink &operator=(const RNDISLink &) = delete;
    ~RNDISLink() { close(); }

    kern_return_t open(IOService *client, IOUSBHostInterface *control);
    void close();
    const uint8_t *hardwareAddress() const { return mac; }
    kern_return_t transmit(const uint8_t *frame, size_t length);
    using FrameHandler = void (*)(void *, const uint8_t *, size_t);
    kern_return_t receive(FrameHandler handler, void *context, uint32_t timeoutMs);

private:
    static bool sendControl(void *context, uint8_t *message, uint16_t length);
    static size_t readControl(void *context, uint8_t *message, uint16_t capacity);
    kern_return_t findDataInterface();
    kern_return_t openPipes(IOUSBHostInterface *interface, bool isControl);

    IOService *owner = nullptr;
    IOUSBHostInterface *control = nullptr, *data = nullptr;
    IOUSBHostPipe *notify = nullptr, *input = nullptr, *output = nullptr;
    IOBufferMemoryDescriptor *buffer = nullptr;
    uint8_t *bytes = nullptr;
    uint8_t mac[6] = {};
    uint32_t maxOut = 0;
    bool controlOpen = false, dataOpen = false, sessionAttempted = false;
};
#endif
