#include "BridgeyEthernet.h"
#include "RNDISLink.hpp"
#include <DriverKit/IODispatchQueue.h>
#include <DriverKit/IOLib.h>
#include <DriverKit/IOTimerDispatchSource.h>
#include <NetworkingDriverKit/IOUserNetworkPacketBufferPool.h>
#include <NetworkingDriverKit/IOUserNetworkTxSubmissionQueue.h>
#include <NetworkingDriverKit/IOUserNetworkTxCompletionQueue.h>
#include <NetworkingDriverKit/IOUserNetworkRxSubmissionQueue.h>
#include <NetworkingDriverKit/IOUserNetworkRxCompletionQueue.h>
#include <time.h>

static constexpr uint32_t queueCapacity = 32, bufferSize = 2048, mtu = 1500;
static constexpr MediaWord media = kIOUserNetworkMediaEthernetAuto;

struct BridgeyEthernet_IVars {
    RNDISLink usb;
    IOLock *lock = nullptr;
    IOUserNetworkPacketBufferPool *pool = nullptr;
    IOUserNetworkTxSubmissionQueue *tx = nullptr;
    IOUserNetworkTxCompletionQueue *txDone = nullptr;
    IOUserNetworkRxSubmissionQueue *rx = nullptr;
    IOUserNetworkRxCompletionQueue *rxDone = nullptr;
    IOTimerDispatchSource *timer = nullptr;
    OSAction *poll = nullptr;
    IOUserNetworkPacket *pendingTxCompletion = nullptr;
    ether_addr_t mac = {};
    bool enabled = false, stopping = false;

    kern_return_t createQueues(BridgeyEthernet *driver, IODispatchQueue *q) {
        IOUserNetworkPacketBufferPoolOptions options = {};
        options.packetCount = options.bufferCount = 4 * queueCapacity;
        options.bufferSize = bufferSize;
        options.maxBuffersPerPacket = 1;
        options.poolFlags = PoolFlagMapToDext | PoolFlagIODirectionIn | PoolFlagIODirectionOut;
        IOReturn s = IOUserNetworkPacketBufferPool::CreateWithOptions(driver, "Bridgey RNDIS", &options, &pool);
        if (!s) s = IOUserNetworkTxSubmissionQueue::Create(pool, driver, queueCapacity, 0, q, &tx);
        if (!s) s = IOUserNetworkTxCompletionQueue::Create(pool, driver, queueCapacity, 1, q, &txDone);
        if (!s) s = IOUserNetworkRxSubmissionQueue::Create(pool, driver, queueCapacity, 2, q, &rx);
        if (!s) s = IOUserNetworkRxCompletionQueue::Create(pool, driver, queueCapacity, 3, q, &rxDone);
        return s;
    }

    IOReturn setQueuesEnabled(bool on) {
        IOUserNetworkPacketQueue *queues[] = {tx, rx, txDone, rxDone};
        IOReturn firstError = kIOReturnSuccess;
        for (size_t i = 0; i < 4; i++) {
            IOReturn s = queues[i]->setEnable(on);
            if (s && !firstError) firstError = s;
            if (s && on) {
                while (i) queues[--i]->setEnable(false);
                break;
            }
        }
        return firstError;
    }

    IOReturn schedulePoll() {
        return timer->WakeAtTime(kIOTimerClockUptimeRaw, clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + 1000000, 1000000);
    }

    static uint8_t *frameStorage(IOUserNetworkPacket *packet, size_t length) {
        uint64_t base = packet->getDataVirtualAddress();
        size_t offset = packet->getDataOff();
        if (!base || offset > bufferSize || length > bufferSize - offset) return nullptr;
        return reinterpret_cast<uint8_t *>(base) + offset;
    }

    static void deliver(void *context, const uint8_t *frame, size_t length) {
        auto state = static_cast<BridgeyEthernet_IVars *>(context);
        IOUserNetworkPacket *packet = nullptr;
        if (state->rx->DequeuePackets(&packet, 1) != 1 &&
            state->pool->allocatePacket(&packet, kIOUserNetworkNonBlocking) != kIOReturnSuccess) return;
        if (!packet) return;
        auto destination = frameStorage(packet, length);
        if (destination && !packet->setDataLength(static_cast<uint32_t>(length))) {
            memcpy(destination, frame, length);
            if (!state->rxDone->enqueuePackets(&packet, 1)) return;
        }
        state->pool->deallocatePacket(packet);
    }

    bool returnTransmittedPacket() {
        if (!pendingTxCompletion) return true;
        if (txDone->enqueuePackets(&pendingTxCompletion, 1)) return false;
        pendingTxCompletion = nullptr;
        return true;
    }

    kern_return_t exchangeFrames() {
        for (unsigned i = 0; i < 8; i++) {
            if (!returnTransmittedPacket()) break;
            IOUserNetworkPacket *packet = nullptr;
            if (tx->DequeuePackets(&packet, 1) != 1 || !packet) break;
            size_t length = packet->getDataLength();
            const uint8_t *frame = frameStorage(packet, length);
            kern_return_t s = frame ? usb.transmit(frame, length) : kIOReturnBadArgument;
            pendingTxCompletion = packet;
            if (s == kIOReturnNoDevice || s == kIOReturnOffline) return s;
            if (s) break;
        }
        returnTransmittedPacket();
        return usb.receive(deliver, this, 10);
    }

    void releaseResources() {
        if (pendingTxCompletion) {
            pool->deallocatePacket(pendingTxCompletion);
            pendingTxCompletion = nullptr;
        }
        OSSafeReleaseNULL(timer);
        OSSafeReleaseNULL(poll);
        OSSafeReleaseNULL(tx);
        OSSafeReleaseNULL(txDone);
        OSSafeReleaseNULL(rx);
        OSSafeReleaseNULL(rxDone);
        OSSafeReleaseNULL(pool);
        usb.close();
    }
};

bool BridgeyEthernet::init() {
    if (!IOUserNetworkEthernet::init()) return false;
    ivars = new BridgeyEthernet_IVars;
    if (!ivars) return false;
    ivars->lock = IOLockAlloc();
    return ivars->lock != nullptr;
}

void BridgeyEthernet::free() {
    if (ivars) {
        if (ivars->lock) IOLockFree(ivars->lock);
        delete ivars;
    }
    IOUserNetworkEthernet::free();
}

kern_return_t IMPL(BridgeyEthernet, Start) {
    IOReturn s = Start(provider, SUPERDISPATCH);
    if (s) return s;
    auto control = OSDynamicCast(IOUSBHostInterface, provider);
    s = ivars->usb.open(this, control);
    IODispatchQueue *queue = nullptr;
    if (!s) s = CopyDispatchQueue(kIOServiceDefaultQueueName, &queue);
    if (!s) s = ivars->createQueues(this, queue);
    if (!s) s = IOTimerDispatchSource::Create(queue, &ivars->timer);
    OSSafeReleaseNULL(queue);
    if (!s) s = CreateActionPoll(0, &ivars->poll);
    if (!s) s = ivars->timer->SetHandler(ivars->poll);
    if (!s) s = ivars->timer->SetEnable(true);
    if (!s) {
        memcpy(ivars->mac.octet, ivars->usb.hardwareAddress(), 6);
        IOUserNetworkPacketQueue *queues[] = {ivars->tx, ivars->rx, ivars->txDone, ivars->rxDone};
        s = registerEthernetInterface(ivars->mac, queues, 4, ivars->pool, ivars->pool);
    }
    if (s) {
        endSession(provider);
        return s;
    }
    RegisterService();
    return kIOReturnSuccess;
}

kern_return_t IMPL(BridgeyEthernet, Stop) {
    return endSession(provider);
}

kern_return_t BridgeyEthernet::endSession(IOService *provider) {
    IOLockLock(ivars->lock);
    if (ivars->stopping) {
        IOLockUnlock(ivars->lock);
        return kIOReturnSuccess;
    }
    ivars->stopping = true;
    if (ivars->enabled) {
        ivars->returnTransmittedPacket();
        ivars->setQueuesEnabled(false);
    }
    ivars->enabled = false;
    IOLockUnlock(ivars->lock);
    if (!ivars->timer) {
        ivars->releaseResources();
        return Stop(provider, SUPERDISPATCH);
    }
    ivars->timer->SetEnable(false);
    // Drain queued callbacks before releasing their targets, queues and pipes.
    retain();
    provider->retain();
    ivars->timer->Cancel(^{
        ivars->releaseResources();
        Stop(provider, SUPERDISPATCH);
        provider->release();
        release();
    });
    return kIOReturnSuccess;
}

IOReturn BridgeyEthernet::setInterfaceEnable(bool enable) {
    IOReturn s = IOUserNetworkEthernet::setInterfaceEnable(enable);
    if (s) return s;
    IOLockLock(ivars->lock);
    if (ivars->stopping) {
        s = enable ? kIOReturnOffline : kIOReturnSuccess;
    } else if (enable != ivars->enabled) {
        if (!enable) ivars->returnTransmittedPacket();
        s = ivars->setQueuesEnabled(enable);
        if (!s && enable) {
            s = ivars->schedulePoll();
            if (s) ivars->setQueuesEnabled(false);
        }
        ivars->enabled = enable && !s;
    }
    IOLockUnlock(ivars->lock);
    if (s && enable) IOUserNetworkEthernet::setInterfaceEnable(false);
    if (!s) reportLinkStatus(enable ? kIOUserNetworkLinkStatusActive : kIOUserNetworkLinkStatusInactive, media);
    return s;
}

void IMPL(BridgeyEthernet, Poll) {
    (void)action; (void)time;
    IOLockLock(ivars->lock);
    bool offline = false;
    if (ivars->enabled && !ivars->stopping) {
        IOReturn s = ivars->exchangeFrames();
        offline = s == kIOReturnNoDevice || s == kIOReturnOffline || ivars->schedulePoll() != kIOReturnSuccess;
        if (offline) {
            ivars->enabled = false;
            ivars->setQueuesEnabled(false);
        }
    }
    IOLockUnlock(ivars->lock);
    if (offline) reportLinkStatus(kIOUserNetworkLinkStatusInactive, media);
}

IOReturn BridgeyEthernet::getHardwareAddress(ether_addr_t *address) {
    if (!address) return kIOReturnBadArgument;
    *address = ivars->mac;
    return kIOReturnSuccess;
}

IOReturn BridgeyEthernet::getSupportedMediaArray(MediaWord *array, uint32_t *count) {
    if (!count) return kIOReturnBadArgument;
    if (array) array[0] = media;
    *count = 1;
    return kIOReturnSuccess;
}

uint32_t BridgeyEthernet::getMaxTransferUnit() { return mtu; }
IOReturn BridgeyEthernet::setMaxTransferUnit(uint32_t value) { return value == mtu ? kIOReturnSuccess : kIOReturnUnsupported; }
uint32_t BridgeyEthernet::getHardwareAssists() { return 0; }

// The modern family drives queue state through setInterfaceEnable().
IOReturn BridgeyEthernet::SetInterfaceEnable_Impl(bool) { return kIOReturnSuccess; }
IOReturn BridgeyEthernet::SetMTU_Impl(uint32_t value) { return setMaxTransferUnit(value); }
IOReturn BridgeyEthernet::GetMaxTransferUnit_Impl(uint32_t *value) {
    if (!value) return kIOReturnBadArgument;
    *value = mtu;
    return kIOReturnSuccess;
}
IOReturn BridgeyEthernet::GetHardwareAssists_Impl(uint32_t *value) {
    if (!value) return kIOReturnBadArgument;
    *value = 0;
    return kIOReturnSuccess;
}
IOReturn BridgeyEthernet::SetHardwareAssists_Impl(uint32_t value) { return value ? kIOReturnUnsupported : kIOReturnSuccess; }
IOReturn BridgeyEthernet::SetMulticastAddresses_Impl(const IOUserNetworkMACAddress *, uint32_t) { return kIOReturnSuccess; }
IOReturn BridgeyEthernet::SetAllMulticastModeEnable_Impl(bool) { return kIOReturnSuccess; }
IOReturn BridgeyEthernet::SetPromiscuousModeEnable_Impl(bool enable) { return enable ? kIOReturnUnsupported : kIOReturnSuccess; }
IOReturn BridgeyEthernet::SetWakeOnMagicPacketEnable_Impl(bool enable) { return enable ? kIOReturnUnsupported : kIOReturnSuccess; }
IOReturn BridgeyEthernet::SelectMediaType_Impl(IOUserNetworkMediaType type) { return type == media ? kIOReturnSuccess : kIOReturnUnsupported; }
