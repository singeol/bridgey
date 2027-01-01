import Foundation
import Network

// A probe only establishes TCP. It never calls the pairing decoder, sends
// application data, changes trust, or replaces an active Bluetooth or relay session.
@MainActor
final class LANAvailabilityCheck {
    private var active: NWConnection?

    func start(_ connection: NWConnection, onReady: (() -> Void)? = nil) {
        guard active == nil else { connection.cancel(); return }
        active = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            DispatchQueue.main.async {
                guard let self, let connection, self.active === connection else { return }
                switch state {
                case .ready:
                    if let onReady {
                        self.stop()
                        onReady()
                    } else {
                        // Allow the phone's connect() to complete before closing.
                        self.expire(connection, after: 0.25)
                    }
                case .failed, .cancelled: self.stop()
                default: break
                }
            }
        }
        expire(connection, after: 2)
        connection.start(queue: .main)
    }

    private func expire(_ connection: NWConnection, after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak connection] in
            guard let self, let connection, self.active === connection else { return }
            self.stop()
        }
    }

    func stop() {
        active?.cancel()
        active = nil
    }
}

// Keep the device identity across retries, never the address. A stale Bonjour
// record cannot authenticate a session, even if its old host is now reachable.
enum LANReconnect {
    static func candidate(_ peers: [DiscoveredPeer], localID: String, trusted: Set<String>,
                          target: String? = nil) -> DiscoveredPeer? {
        peers.first { peer in
            guard let id = peer.deviceIDHint, trusted.contains(id), localID < id,
                  target == nil || id == target, peer.platformHint == "android",
                  peer.protocolVersionHint == HybridHandshake.version, peer.port == 42_458,
                  let host = peer.host?.lowercased() else { return false }
            return host.hasSuffix(".local.") || host.hasSuffix(".local")
        }
    }

    // NetService returns sockaddr records. A second path may use only a private
    // IPv4 address from this service, never a host or port from its TXT data.
    static func privateIPv4(_ addresses: [Data]) -> String? {
        for data in addresses where data.count >= MemoryLayout<sockaddr_in>.size {
            let address = data.withUnsafeBytes { $0.loadUnaligned(as: sockaddr_in.self) }
            guard address.sin_family == AF_INET, address.sin_len == MemoryLayout<sockaddr_in>.size else { continue }
            let bytes = withUnsafeBytes(of: address.sin_addr) { Array($0) }
            if bytes[0] == 10 || bytes[0] == 192 && bytes[1] == 168 ||
                bytes[0] == 172 && (16...31).contains(bytes[1]) {
                return bytes.map(String.init).joined(separator: ".")
            }
        }
        return nil
    }

    static func matches(_ attempt: DiscoveredPeer, in peers: [DiscoveredPeer]) -> Bool {
        peers.contains { $0.serviceName == attempt.serviceName && $0.deviceIDHint == attempt.deviceIDHint &&
            $0.host == attempt.host && $0.port == attempt.port }
    }
}

struct LANReturnTracker {
    private var previous: [DiscoveredPeer] = []

    // A user-selected Bluetooth session wins over a previously visible LAN
    // endpoint. A relay session is automatic, so consider cached endpoints
    // once when the relay becomes ready and again after the last transfer.
    mutating func update(
        _ peers: [DiscoveredPeer], fallbackPeer: String?, recheckRelay: Bool = false,
        transferring: Bool = false
    ) -> DiscoveredPeer? {
        if transferring, fallbackPeer != nil {
            // Keep new endpoints fresh until the last transfer has ended.
            previous = previous.filter { old in
                peers.contains { $0.deviceIDHint == old.deviceIDHint && $0.host == old.host && $0.port == old.port }
            }
            return nil
        }
        defer { previous = peers }
        guard let id = fallbackPeer else { return nil }
        return peers.first { peer in
            guard peer.deviceIDHint == id, peer.platformHint == "android", let host = peer.host, peer.port == 42_458,
                  host.lowercased().hasSuffix(".local.") || host.lowercased().hasSuffix(".local")
            else { return false }
            return recheckRelay || !previous.contains { $0.deviceIDHint == id && $0.host == host && $0.port == peer.port }
        }
    }

    mutating func deferReturn(to peer: DiscoveredPeer) {
        previous.removeAll { $0 == peer }
    }

    func contains(_ peer: DiscoveredPeer) -> Bool { previous.contains(peer) }
}
