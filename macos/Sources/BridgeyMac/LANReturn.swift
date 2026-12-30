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

struct LANReturnTracker {
    private var previous: [DiscoveredPeer] = []

    // A user-selected Bluetooth session wins over a previously visible LAN
    // endpoint. A relay session is automatic, so consider cached endpoints
    // once when the relay becomes ready as well as on new Bonjour results.
    mutating func update(
        _ peers: [DiscoveredPeer], fallbackPeer: String?, relayJustConnected: Bool = false
    ) -> DiscoveredPeer? {
        defer { previous = peers }
        guard let id = fallbackPeer else { return nil }
        return peers.first { peer in
            guard peer.deviceIDHint == id, peer.platformHint == "android", let host = peer.host, peer.port == 42_458,
                  host.lowercased().hasSuffix(".local.") || host.lowercased().hasSuffix(".local")
            else { return false }
            return relayJustConnected || !previous.contains { $0.deviceIDHint == id && $0.host == host && $0.port == peer.port }
        }
    }

    func contains(_ peer: DiscoveredPeer) -> Bool { previous.contains(peer) }
}
