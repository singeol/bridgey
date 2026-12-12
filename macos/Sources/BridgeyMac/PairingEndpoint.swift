import Foundation
import Network
import SystemConfiguration

struct PairingEndpoint {
    let host: NWEndpoint.Host
    let port: NWEndpoint.Port
    let peerName: String
    let isManual: Bool

    init?(discoveredHost: String, port: Int, peerName: String) {
        guard !discoveredHost.isEmpty, let number = UInt16(exactly: port), number > 0,
              let servicePort = NWEndpoint.Port(rawValue: number) else { return nil }
        host = NWEndpoint.Host(discoveredHost)
        self.port = servicePort
        self.peerName = peerName
        isManual = false
    }

    init?(phoneAddress: String) {
        let value = phoneAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let address = IPv4Address(value),
              address.rawValue.map(String.init).joined(separator: ".") == value else { return nil }
        let bytes = address.rawValue
        let isPrivate = bytes[0] == 10 ||
            (bytes[0] == 172 && (16...31).contains(bytes[1])) ||
            (bytes[0] == 192 && bytes[1] == 168)
        guard isPrivate else { return nil }

        host = .ipv4(address)
        port = BonjourDiscovery.defaultPort
        peerName = L10n.text("pair.phone", fallback: "Android device")
        isManual = true
    }
}

enum WiFiHotspot {
    // When Android hosts the hotspot it normally supplies the Wi-Fi router.
    // Other services (especially VPNs) may own the system's default route.
    static func routerAddress() -> String? {
        guard let interfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface],
              let store = SCDynamicStoreCreate(nil, "Bridgey" as CFString, nil, nil),
              let services = SCDynamicStoreCopyMultiple(
                  store, nil, ["State:/Network/Service/[^/]+/IPv4$"] as CFArray
              ) as? [String: [String: Any]] else { return nil }
        let wifiNames = interfaces.compactMap { interface -> String? in
            guard SCNetworkInterfaceGetInterfaceType(interface) == kSCNetworkInterfaceTypeIEEE80211 else { return nil }
            return SCNetworkInterfaceGetBSDName(interface) as String?
        }
        return suggestedRouter(wifiNames: wifiNames, services: Array(services.values))
    }

    static func suggestedRouter(wifiNames: [String], services: [[String: Any]]) -> String? {
        let routers = services.compactMap { service -> String? in
            guard let name = service[kSCPropInterfaceName as String] as? String,
                  wifiNames.contains(name),
                  let router = service[kSCPropNetIPv4Router as String] as? String,
                  PairingEndpoint(phoneAddress: router) != nil else { return nil }
            return router
        }
        return Set(routers).count == 1 ? routers.first : nil
    }
}
