import CoreBluetooth
import Foundation

// Only advertise while the user is explicitly waiting. The suffix carries
// the system-assigned L2CAP PSM, never an identity or a pairing secret.
final class BluetoothListener: NSObject, CBPeripheralManagerDelegate {
    static let servicePrefix = "5a742910-3afe-4831-a8af-9a9dc401"
    static let fileChunkSize = 4 * 1024
    static let fileTimeout: TimeInterval = 20
    static let features: Set<BridgeyFeature> = [
        .battery, .clipboard, .ping, .media, .files, .findDevice, .links, .notifications, .calls
    ]
    static let kinds = RelayConfiguration.kinds.union([
        "quick.request", "quick.result", "media.state",
        "find.start", "find.stop", "find.started", "find.stopped",
        "notifications.post", "notifications.remove", "notifications.dismiss", "notifications.action",
        "calls.request", "calls.started", "calls.confirmation_required", "calls.rejected",
        "files.offer", "files.accept", "files.rejected", "files.chunk", "files.chunk.ack",
        "files.complete", "files.complete.ack", "files.cancel", "files.cancel.ack"
    ])
    private var manager: CBPeripheralManager?
    private var port: CBL2CAPPSM?
    private var timeout: DispatchWorkItem?
    private var onResult: ((BluetoothLink?) -> Void)?

    func start(_ result: @escaping (BluetoothLink?) -> Void) {
        stop()
        onResult = result
        manager = CBPeripheralManager(delegate: self, queue: .main)
        let work = DispatchWorkItem { [weak self] in self?.finish(nil) }
        timeout = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 90, execute: work)
    }

    func stop() {
        timeout?.cancel()
        timeout = nil
        onResult = nil
        manager?.delegate = nil
        if let manager, manager.state == .poweredOn {
            manager.stopAdvertising()
            if let port { manager.unpublishL2CAPChannel(port) }
        }
        port = nil
        manager = nil
    }

    private func finish(_ link: BluetoothLink?) {
        let deliver = onResult
        stop()
        deliver?(link)
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        guard peripheral === manager else { return }
        switch peripheral.state {
        case .poweredOn: peripheral.publishL2CAPChannel(withEncryption: true)
        case .unknown, .resetting: break
        default: finish(nil)
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didPublishL2CAPChannel psm: CBL2CAPPSM, error: Error?) {
        guard peripheral === manager else { return }
        guard error == nil, psm > 0 else { finish(nil); return }
        port = psm
        let uuid = CBUUID(string: Self.servicePrefix + String(format: "%04x", Int(psm)))
        peripheral.startAdvertising([CBAdvertisementDataServiceUUIDsKey: [uuid]])
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if peripheral === manager && error != nil { finish(nil) }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard peripheral === manager, onResult != nil, error == nil,
              let channel, channel.psm == port else {
            channel?.inputStream.close()
            channel?.outputStream.close()
            return
        }
        // Unpublishing closes active L2CAP streams. Transfer ownership of the
        // PSM and manager to the link and only stop advertising at this point.
        peripheral.stopAdvertising()
        manager = nil
        port = nil
        finish(BluetoothLink(channel, manager: peripheral))
    }
}

protocol BluetoothTransport: AnyObject {
    var onBytes: ((Data) -> Void)? { get set }
    var onFailure: (() -> Void)? { get set }
    func open()
    func send(_ bytes: Data)
    func close()
}

// Both streams run on the main run loop. Respect partial writes and bound the
// output queue so a slow link cannot accumulate old media states indefinitely.
final class BluetoothLink: NSObject, StreamDelegate, CBPeripheralManagerDelegate, BluetoothTransport {
    private let channel: CBL2CAPChannel
    private let manager: CBPeripheralManager
    private var pending = Data()
    private var closed = false
    var onBytes: ((Data) -> Void)?
    var onFailure: (() -> Void)?

    init(_ channel: CBL2CAPChannel, manager: CBPeripheralManager) {
        self.channel = channel
        self.manager = manager
        super.init()
        manager.delegate = self
    }

    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        if peripheral.state != .poweredOn { fail() }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didOpen extra: CBL2CAPChannel?, error: Error?) {
        extra?.inputStream.close()
        extra?.outputStream.close()
    }

    func open() {
        for stream in [channel.inputStream as Stream, channel.outputStream as Stream] {
            stream.delegate = self
            stream.schedule(in: .main, forMode: .common)
            stream.open()
        }
    }

    func send(_ bytes: Data) {
        guard !closed else { return }
        guard pending.count + bytes.count <= 4 * maximumProtocolFrameBytes else { fail(); return }
        pending.append(bytes)
        flush()
    }

    private func flush() {
        while !pending.isEmpty && channel.outputStream.hasSpaceAvailable {
            let count = pending.withUnsafeBytes { raw -> Int in
                guard let start = raw.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return channel.outputStream.write(start, maxLength: min(4096, raw.count))
            }
            if count < 0 { fail(); return }
            if count == 0 { return }
            pending.removeFirst(count)
        }
    }

    func stream(_ stream: Stream, handle eventCode: Stream.Event) {
        guard !closed else { return }
        switch eventCode {
        case .hasSpaceAvailable: flush()
        case .hasBytesAvailable:
            var bytes = [UInt8](repeating: 0, count: 4096)
            let count = channel.inputStream.read(&bytes, maxLength: bytes.count)
            guard count > 0 else { fail(); return }
            onBytes?(Data(bytes.prefix(count)))
        case .errorOccurred, .endEncountered: fail()
        default: break
        }
    }

    private func fail() {
        let handler = onFailure
        close()
        handler?()
    }

    func close() {
        guard !closed else { return }
        closed = true
        for stream in [channel.inputStream as Stream, channel.outputStream as Stream] {
            stream.delegate = nil
            stream.remove(from: .main, forMode: .common)
            stream.close()
        }
        manager.delegate = nil
        if manager.state == .poweredOn { manager.unpublishL2CAPChannel(channel.psm) }
        pending.removeAll()
        onFailure = nil
        onBytes = nil
    }
}
