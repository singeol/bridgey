import Network
import XCTest
@testable import BridgeyMac

final class PairingEndpointTests: XCTestCase {
    func testPhoneAddressesUseLiteralIPv4AndTheExistingListener() throws {
        for ip in ["10.0.0.12", "172.16.0.1", "172.31.255.1", "192.168.43.1"] {
            let target = try XCTUnwrap(PairingEndpoint(phoneAddress: "  \(ip)\n"))
            XCTAssertEqual(target.host, .ipv4(try XCTUnwrap(IPv4Address(ip))))
            XCTAssertEqual(target.port.rawValue, 42_458)
            XCTAssertTrue(target.isManual)
            XCTAssertFalse(target.peerName.contains(ip))
        }
    }

    func testRejectsUnusableOrAmbiguousInput() {
        for value in [
            "", "127.0.0.1", "0.0.0.0", "224.0.0.1", "255.255.255.255", "169.254.1.1",
            "172.15.255.255", "172.32.0.1", "192.169.0.1", "203.0.113.1", "::1", "phone.local",
            "10.1", "10.0.0.256", "10.0.0.01", "10.0.0.1:42458", "10.0.0.1%en0",
            "10.0.0.1\u{0}ignored", "https://192.168.1.4", "192.168.1.4\n10.0.0.1"
        ] {
            XCTAssertNil(PairingEndpoint(phoneAddress: value), value)
        }
    }

    func testHotspotSuggestionUsesOnlyAnUnambiguousPrivateWiFiRouter() {
        let wifi = ["InterfaceName": "en0", "Router": "192.168.43.1"]
        let vpn = ["InterfaceName": "utun3", "Router": "10.0.0.1"]
        let wired = ["InterfaceName": "en7", "Router": "172.20.10.1"]
        let publicRouter = ["InterfaceName": "en0", "Router": "203.0.113.1"]
        XCTAssertEqual(
            WiFiHotspot.suggestedRouter(wifiNames: ["en0"], services: [vpn, wifi, wired, wifi]),
            "192.168.43.1"
        )
        XCTAssertNil(WiFiHotspot.suggestedRouter(wifiNames: ["en0"], services: [publicRouter, vpn, wired]))
        XCTAssertNil(WiFiHotspot.suggestedRouter(wifiNames: ["en0", "en7"], services: [wifi, wired]))
        XCTAssertNil(WiFiHotspot.suggestedRouter(wifiNames: [], services: [wifi]))
    }

    func testBonjourRetainsResolvedHostAndPort() throws {
        let target = try XCTUnwrap(PairingEndpoint(discoveredHost: "phone.local.", port: 43210, peerName: "Phone"))
        XCTAssertEqual(target.host, NWEndpoint.Host("phone.local."))
        XCTAssertEqual(target.port.rawValue, 43210)
        XCTAssertEqual(target.peerName, "Phone")
        XCTAssertFalse(target.isManual)
        for port in [-1, 0, 65_536] {
            XCTAssertNil(PairingEndpoint(discoveredHost: "phone.local.", port: port, peerName: "Phone"))
        }
    }
}
