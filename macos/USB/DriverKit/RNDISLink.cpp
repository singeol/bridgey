#include "RNDISLink.hpp"

static constexpr uint32_t controlTimeout = 1500;

static bool matchesInterface(const IOUSBInterfaceDescriptor *d, bool control) {
    if (!d || d->bAlternateSetting != 0) return false;
    return control ? d->bInterfaceNumber == 0 && d->bInterfaceClass == 0xe0 &&
                     d->bInterfaceSubClass == 1 && d->bInterfaceProtocol == 3
                   : d->bInterfaceNumber == 1 && d->bInterfaceClass == 0x0a &&
                     d->bInterfaceSubClass == 0 && d->bInterfaceProtocol == 0;
}

kern_return_t RNDISLink::findDataInterface() {
    IOUSBHostDevice *device = nullptr;
    kern_return_t status = control->CopyDevice(&device);
    if (status != kIOReturnSuccess) return status;
    const auto *descriptor = device->CopyDeviceDescriptor();
    bool supported = descriptor && descriptor->idVendor == 0x04e8 && descriptor->idProduct == 0x6864;
    if (descriptor) IOUSBHostFreeDescriptor(descriptor);
    uintptr_t iterator = 0;
    status = supported ? device->CreateInterfaceIterator(&iterator) : kIOReturnUnsupported;
    if (status == kIOReturnSuccess) {
        IOUSBHostInterface *candidate = nullptr;
        while (device->CopyInterface(iterator, &candidate) == kIOReturnSuccess && candidate) {
            const auto *config = candidate->CopyConfigurationDescriptor();
            bool match = config && matchesInterface(candidate->GetInterfaceDescriptor(config), false);
            if (config) IOUSBHostFreeDescriptor(config);
            if (match) { data = candidate; break; }
            candidate->release();
            candidate = nullptr;
        }
        device->DestroyInterfaceIterator(iterator);
        status = data ? kIOReturnSuccess : kIOReturnNotFound;
    }
    device->release();
    return status;
}

kern_return_t RNDISLink::openPipes(IOUSBHostInterface *interface, bool isControl) {
    const auto *config = interface->CopyConfigurationDescriptor();
    if (!config) return kIOReturnNotFound;
    const auto *iface = interface->GetInterfaceDescriptor(config);
    kern_return_t status = kIOReturnUnsupported;
    if (matchesInterface(iface, isControl)) {
        const IOUSBDescriptorHeader *previous = nullptr;
        while (const auto *ep = IOUSBGetNextEndpointDescriptor(config, iface, previous)) {
            previous = reinterpret_cast<const IOUSBDescriptorHeader *>(ep);
            bool in = (ep->bEndpointAddress & 0x80) != 0;
            uint8_t type = ep->bmAttributes & 3;
            IOUSBHostPipe **pipe = nullptr;
            if (isControl && in && type == 3) pipe = &notify;
            if (!isControl && type == 2) pipe = in ? &input : &output;
            if (pipe && !*pipe) {
                status = interface->CopyPipe(ep->bEndpointAddress, pipe);
                if (status != kIOReturnSuccess) break;
            }
        }
        if (status == kIOReturnSuccess && !(isControl ? notify != nullptr : input && output))
            status = kIOReturnNotFound;
    }
    IOUSBHostFreeDescriptor(config);
    return status;
}

kern_return_t RNDISLink::open(IOService *client, IOUSBHostInterface *provider) {
    if (owner || !client || !provider) return kIOReturnBadArgument;
    owner = client; // The service owns this object and closes it from Stop.
    provider->retain();
    control = provider;
    kern_return_t s = control->Open(owner, 0, nullptr);
    controlOpen = s == kIOReturnSuccess;
    if (controlOpen) s = openPipes(control, true);
    if (s == kIOReturnSuccess) s = findDataInterface();
    if (s == kIOReturnSuccess) {
        s = data->Open(owner, 0, nullptr);
        dataOpen = s == kIOReturnSuccess;
    }
    if (s == kIOReturnSuccess) s = openPipes(data, false);
    if (s == kIOReturnSuccess) s = data->CreateIOBuffer(kIOMemoryDirectionInOut, RNDIS_BUFFER_SIZE, &buffer);
    if (s == kIOReturnSuccess) {
        IOAddressSegment range = {};
        s = buffer->GetAddressRange(&range);
        if (s == kIOReturnSuccess && (!range.address || range.length < RNDIS_BUFFER_SIZE)) s = kIOReturnNoMemory;
        if (s == kIOReturnSuccess) bytes = reinterpret_cast<uint8_t *>(range.address);
    }
    if (s == kIOReturnSuccess) {
        const rndis_control io = {this, sendControl, readControl};
        sessionAttempted = true;
        if (!rndis_start_session(&io, 0x0d, mac, &maxOut)) s = kIOReturnIOError;
    }
    if (s != kIOReturnSuccess) close();
    return s;
}

bool RNDISLink::sendControl(void *context, uint8_t *message, uint16_t length) {
    auto link = static_cast<RNDISLink *>(context);
    memcpy(link->bytes, message, length);
    uint16_t sent = 0;
    return link->control->DeviceRequest(0x21, 0, 0, 0, length, link->buffer, &sent, controlTimeout)
           == kIOReturnSuccess && sent == length;
}

size_t RNDISLink::readControl(void *context, uint8_t *message, uint16_t capacity) {
    auto link = static_cast<RNDISLink *>(context);
    for (unsigned attempt = 0; attempt < 4; attempt++) {
        uint32_t used = 0;
        if (link->notify->IO(link->buffer, 8, &used, controlTimeout) != kIOReturnSuccess) return 0;
        if (used != 8 || rndis_read_le32(link->bytes) != 1) continue;
        uint16_t received = 0;
        if (link->control->DeviceRequest(0xa1, 1, 0, 0, capacity, link->buffer, &received, controlTimeout)
            != kIOReturnSuccess || received > capacity) return 0;
        memcpy(message, link->bytes, received);
        return received;
    }
    return 0;
}

kern_return_t RNDISLink::transmit(const uint8_t *frame, size_t length) {
    if (!sessionAttempted) return kIOReturnNotReady;
    size_t size = rndis_encode_packet(bytes, RNDIS_BUFFER_SIZE, frame, length);
    if (!size || size > maxOut) return kIOReturnBadArgument;
    uint32_t sent = 0;
    kern_return_t s = output->IO(buffer, static_cast<uint32_t>(size), &sent, controlTimeout);
    return s == kIOReturnSuccess && sent != size ? kIOReturnUnderrun : s;
}

kern_return_t RNDISLink::receive(FrameHandler handler, void *context, uint32_t timeoutMs) {
    if (!sessionAttempted) return kIOReturnNotReady;
    if (!handler || !timeoutMs) return kIOReturnBadArgument;
    uint32_t received = 0;
    kern_return_t s = input->IO(buffer, RNDIS_BUFFER_SIZE, &received, timeoutMs);
    if (s != kIOReturnSuccess || received > RNDIS_BUFFER_SIZE) return s == kIOReturnSuccess ? kIOReturnOverrun : s;
    size_t offset = 0;
    while (offset < received) {
        size_t length;
        const uint8_t *frame;
        size_t used = rndis_decode_packet(bytes + offset, received - offset, &frame, &length);
        if (!used) break;
        handler(context, frame, length);
        offset += used;
    }
    return kIOReturnSuccess;
}

void RNDISLink::close() {
    if (sessionAttempted) {
        const rndis_control io = {this, sendControl, readControl};
        rndis_end_session(&io);
    }
    sessionAttempted = false;
    bytes = nullptr;
    OSSafeReleaseNULL(buffer);
    OSSafeReleaseNULL(output);
    OSSafeReleaseNULL(input);
    OSSafeReleaseNULL(notify);
    if (dataOpen) data->Close(owner, 0);
    if (controlOpen) control->Close(owner, 0);
    dataOpen = controlOpen = false;
    OSSafeReleaseNULL(data);
    OSSafeReleaseNULL(control);
    owner = nullptr;
}
