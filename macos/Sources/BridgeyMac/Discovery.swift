import Foundation
import CryptoKit

enum LegacyPreferences {
    static func migrateIfNeeded() {
        let current = UserDefaults.standard
        guard !current.bool(forKey: "legacyPreferencesMigrated"),
              let legacy = UserDefaults(suiteName: "BridgeyMac") else { return }
        if let deviceID = legacy.string(forKey: "deviceID"), UUID(uuidString: deviceID) != nil {
            current.set(deviceID, forKey: "deviceID")
        }
        let trustedIDs = legacy.stringArray(forKey: "trustedDeviceIDs") ?? []
        if !trustedIDs.isEmpty {
            _ = MacTrustRegistry(migrating: [legacy])
        }
        current.set(true, forKey: "legacyPreferencesMigrated")
    }
}

struct DiscoveredPeer: Identifiable, Equatable {
    let serviceName: String
    var deviceIDHint: String?
    var deviceNameHint: String
    let platformHint: String?
    let protocolVersionHint: Int?
    var host: String?
    var port: Int?
    var pairingFingerprint: String? = nil
    var alias: String? = nil

    var id: String { serviceName }
}

enum DiscoveryTXTRecord {
    static func parse(serviceName: String, attributes: [String: Data]) -> DiscoveredPeer {
        let id = decode(attributes["id"], limit: 36).flatMap {
            UUID(uuidString: $0) == nil ? nil : $0.lowercased()
        }
        let decodedName = decode(attributes["name"], limit: 64)
        let name = decodedName?.isEmpty == false ? decodedName! : String(serviceName.prefix(64))
        let platform = decode(attributes["platform"], limit: 16).flatMap {
            $0.range(of: "^[a-z][a-z0-9-]{0,15}$", options: .regularExpression) == nil ? nil : $0
        }
        let version = decode(attributes["version"], limit: 8)
            .flatMap(Int.init)
            .flatMap { $0 > 0 ? $0 : nil }
        return DiscoveredPeer(
            serviceName: serviceName,
            deviceIDHint: id,
            deviceNameHint: name,
            platformHint: platform,
            protocolVersionHint: version,
            host: nil,
            port: nil,
            pairingFingerprint: decode(attributes["pairfp"], limit: 44).flatMap {
                $0.utf8.count == 44 && Data(base64Encoded: $0)?.count == 32 ? $0 : nil
            }, alias: id
        )
    }

    private static func decode(_ data: Data?, limit: Int) -> String? {
        guard let data, !data.isEmpty, data.count <= limit else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

// A manual selection is valid for one connection only. A matching hint
// never replaces the peer's signed confirmation or a previously pinned key.
struct NearbySelection {
    let id: String
    private let fingerprint: String

    init?(tap peer: DiscoveredPeer, trusted: Set<String>) {
        guard let id = peer.deviceIDHint, let fingerprint = peer.pairingFingerprint,
              !trusted.contains(id), peer.platformHint == "android", peer.port == 42_458 else { return nil }
        self.id = id
        self.fingerprint = fingerprint
    }

    static func hint(_ alias: String, _ id: String, _ key: String) -> String {
        fingerprint(of: ["bridgey-nearby-v2", alias, id, key].joined(separator: "\0"))
    }

    static func fingerprint(of publicKey: String) -> String {
        Data(SHA256.hash(data: Data(publicKey.utf8))).base64EncodedString()
    }

    func matches(deviceID: String, verifiedKey: String) -> Bool {
        fingerprint == Self.hint(id, deviceID, verifiedKey)
    }
}

@MainActor
final class BonjourDiscovery: NSObject, ObservableObject {
    static let serviceType = "_bridgey._tcp."
    static let defaultPort: Int32 = 42_458

    @Published private(set) var peers: [DiscoveredPeer] = []

    private let browser = NetServiceBrowser()
    private var publishedService: NetService?
    private var services: [String: NetService] = [:]
    private var isRunning = false
    private let deviceID: String
    private let publicKey: String
    private let deviceName: String
    var localDeviceID: String { deviceID }
    var localDeviceName: String { deviceName }
    private var ownServiceName = ""
    private var rotation: DispatchWorkItem?
    private var known: [MacTrustedDevice] = []

    func updateTrustedDevices(_ devices: [MacTrustedDevice]) {
        known = devices
        let updated = peers.compactMap(resolve)
        if updated != peers { peers = updated }
    }

    private func resolve(_ peer: DiscoveredPeer) -> DiscoveredPeer? {
        guard peer.protocolVersionHint == HybridHandshake.version || peer.protocolVersionHint == 2, peer.platformHint == "android", peer.port == Int(Self.defaultPort),
              let alias = peer.alias, let marker = peer.pairingFingerprint else { return nil }
        let trusted = known.first { NearbySelection.hint(alias, $0.id, $0.identityKey) == marker }
        if peer.protocolVersionHint == 2 {
            guard let trusted, Migration07().permits(trusted.id, trusted.identityKey) else { return nil }
        }
        if trusted == nil && known.contains(where: { $0.id == alias }) { return nil }
        var result = peer
        result.deviceIDHint = trusted?.id ?? alias
        result.deviceNameHint = trusted?.name ?? "Android · " + alias.prefix(4)
        return result
    }

    init(deviceName preferredName: String? = nil, publicKey: String) {
        self.publicKey = publicKey
        let defaults = UserDefaults.standard
        if let stored = defaults.string(forKey: "deviceID"), UUID(uuidString: stored) != nil {
            deviceID = stored
        } else {
            deviceID = UUID().uuidString.lowercased()
            defaults.set(deviceID, forKey: "deviceID")
        }
        deviceName = preferredName ?? Host.current().localizedName ?? "Mac"
        super.init()
        browser.delegate = self
        start()
    }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        publish()
        browser.searchForServices(ofType: Self.serviceType, inDomain: "local.")
        BridgeyLog.discovery("browsing started")
    }

    func stop() {
        guard isRunning else { return }
        isRunning = false
        rotation?.cancel()
        browser.stop()
        publishedService?.stop()
        publishedService = nil
        services.removeAll()
        peers.removeAll()
        BridgeyLog.discovery("browsing stopped")
    }

    private func publish() {
        let alias = UUID().uuidString.lowercased()
        ownServiceName = "Bridgey-" + alias.prefix(8)
        let next = DispatchWorkItem { [weak self] in
            guard let self, self.isRunning else { return }
            self.publishedService?.stop()
            self.publish()
        }
        rotation = next
        DispatchQueue.main.asyncAfter(deadline: .now() + 900, execute: next)
        let service = NetService(
            domain: "local.",
            type: Self.serviceType,
            name: ownServiceName,
            port: Self.defaultPort
        )
        service.delegate = self
        service.setTXTRecord(NetService.data(fromTXTRecord: [
            "id": Data(alias.utf8),
            "name": Data(("Mac · " + alias.prefix(4)).utf8),
            "version": Data(String(HybridHandshake.version).utf8),
            "platform": Data("macos".utf8),
            "pairfp": Data(NearbySelection.hint(alias, deviceID, publicKey).utf8),
        ]))
        service.publish()
        publishedService = service
    }

    func localAddress(for peer: DiscoveredPeer) -> String? {
        guard isRunning, LANReconnect.matches(peer, in: peers),
              let service = services[peer.serviceName], service.port == Int(Self.defaultPort),
              service.hostName == peer.host, let addresses = service.addresses else { return nil }
        return LANReconnect.privateIPv4(addresses)
    }

    private func accept(_ service: NetService) {
        guard isRunning, service.name != ownServiceName, services[service.name] === service else { return }
        let attributes = service.txtRecordData().map(NetService.dictionary(fromTXTRecord:)) ?? [:]
        var peer = DiscoveryTXTRecord.parse(serviceName: service.name, attributes: attributes)
        peer.host = service.hostName
        peer.port = service.port > 0 ? service.port : nil
        guard let resolved = resolve(peer) else { return }
        peer = resolved
        let otherPeers = peers.filter { $0.id != peer.id }
        peers = (otherPeers + [peer]).sorted { $0.deviceNameHint.localizedCaseInsensitiveCompare($1.deviceNameHint) == .orderedAscending }
        BridgeyLog.discovery("peer discovered")
    }
}

extension BonjourDiscovery: NetServiceBrowserDelegate {
    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        Task { @MainActor in
            guard service.name != ownServiceName else { return }
            services[service.name] = service
            service.delegate = self
            service.resolve(withTimeout: 5)
        }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        Task { @MainActor in
            services.removeValue(forKey: service.name)
            peers.removeAll { $0.serviceName == service.name }
            BridgeyLog.discovery("peer lost")
        }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        BridgeyLog.discovery("browse failed")
    }
}

extension BonjourDiscovery: NetServiceDelegate {
    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        Task { @MainActor in accept(sender) }
    }

    nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        BridgeyLog.discovery("resolve failed")
    }

    nonisolated func netServiceDidPublish(_ sender: NetService) {
        BridgeyLog.discovery("service published")
    }
}

enum BridgeyLog {
    static func discovery(_ message: String) {
        // Discovery service names are untrusted hints; no payload or secret is logged.
        NSLog("DISCOVERY %@", message)
    }
}
