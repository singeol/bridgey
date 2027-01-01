import Foundation
import Network
import XCTest
@testable import BridgeyMac

final class LANReturnTests: XCTestCase {
    private let phone = DiscoveredPeer(serviceName: "test", deviceIDHint: "phone", deviceNameHint: "Phone",
                                       platformHint: "android", protocolVersionHint: 2,
                                       host: "phone.local.", port: 42_458)

    func testReconnectRequiresCurrentTrustedAdvertisementAndDesignatedInitiator() {
        let current = DiscoveredPeer(serviceName: "fresh", deviceIDHint: "phone", deviceNameHint: "Phone",
                                     platformHint: "android", protocolVersionHint: 3, host: "new.local.", port: 42_458)
        XCTAssertEqual(LANReconnect.candidate([current], localID: "mac", trusted: ["phone"]), current)
        XCTAssertNil(LANReconnect.candidate([], localID: "mac", trusted: ["phone"], target: "phone"))
        XCTAssertNil(LANReconnect.candidate([current], localID: "mac", trusted: ["phone"], target: "other"))
        XCTAssertNil(LANReconnect.candidate([current], localID: "z", trusted: ["phone"]))
        XCTAssertNil(LANReconnect.candidate([current], localID: "mac", trusted: []))
        XCTAssertNil(LANReconnect.candidate([phone], localID: "mac", trusted: ["phone"]))
        var bad = current
        bad.port = 443
        XCTAssertNil(LANReconnect.candidate([bad], localID: "mac", trusted: ["phone"]))
        bad = current
        bad.host = "phone.example.org"
        XCTAssertNil(LANReconnect.candidate([bad], localID: "mac", trusted: ["phone"]))
    }

    func testLocalFallbackOnlyAcceptsPrivateIPv4SocketAddresses() {
        func record(_ octets: [UInt8]) -> Data {
            var bytes = Data(repeating: 0, count: MemoryLayout<sockaddr_in>.size)
            bytes[0] = UInt8(bytes.count)
            bytes[1] = UInt8(AF_INET)
            bytes.replaceSubrange(4...7, with: octets)
            return bytes
        }
        var ipv6 = record([10, 0, 0, 1])
        ipv6[1] = UInt8(AF_INET6)
        let invalid = [Data(), Data([16, 2]), ipv6, record([127, 0, 0, 1]), record([8, 8, 8, 8]),
                       record([172, 32, 0, 1]), record([169, 254, 1, 1])]
        XCTAssertNil(LANReconnect.privateIPv4(invalid))
        XCTAssertEqual(LANReconnect.privateIPv4(invalid + [record([192, 168, 1, 10])]), "192.168.1.10")
        XCTAssertEqual(LANReconnect.privateIPv4([record([10, 2, 0, 5])]), "10.2.0.5")
        XCTAssertEqual(LANReconnect.privateIPv4([record([172, 16, 0, 5])]), "172.16.0.5")
    }

    func testReconnectDiscardsOldEndpointOnLossOrChange() {
        var changed = phone
        changed.host = "new.local."
        XCTAssertFalse(LANReconnect.matches(phone, in: []))
        XCTAssertFalse(LANReconnect.matches(phone, in: [changed]))
        XCTAssertTrue(LANReconnect.matches(changed, in: [changed]))
        changed.deviceIDHint = "other"
        XCTAssertFalse(LANReconnect.matches(changed, in: [phone]))
    }

    func testOnlyNewlyResolvedBluetoothPeerCanTriggerReturn() {
        var tracker = LANReturnTracker()
        XCTAssertNil(tracker.update([phone], fallbackPeer: nil))
        XCTAssertNil(tracker.update([phone], fallbackPeer: "phone"))
        XCTAssertNil(tracker.update([], fallbackPeer: "phone"))
        XCTAssertEqual(tracker.update([phone], fallbackPeer: "phone"), phone)
        XCTAssertNil(tracker.update([phone], fallbackPeer: "phone"))
        XCTAssertTrue(tracker.contains(phone))
        XCTAssertNil(tracker.update([], fallbackPeer: "phone"))
        XCTAssertFalse(tracker.contains(phone))
    }

    func testBluetoothTransferDefersNewLANPeerWithoutForcingAnExistingOne() {
        var tracker = LANReturnTracker()
        XCTAssertNil(tracker.update([phone], fallbackPeer: "phone", transferring: true))
        XCTAssertEqual(tracker.update([phone], fallbackPeer: "phone"), phone)
        XCTAssertNil(tracker.update([phone], fallbackPeer: "phone", transferring: true))
        XCTAssertNil(tracker.update([phone], fallbackPeer: "phone"))
        tracker.deferReturn(to: phone)
        XCTAssertEqual(tracker.update([phone], fallbackPeer: "phone"), phone)
        tracker.deferReturn(to: phone)
        XCTAssertNil(tracker.update([], fallbackPeer: "phone"))
    }

    func testRelayRechecksExistingPeerOnceAfterTheHandshake() {
        var tracker = LANReturnTracker()
        XCTAssertNil(tracker.update([phone], fallbackPeer: nil))
        XCTAssertEqual(tracker.update([phone], fallbackPeer: "phone", recheckRelay: true), phone)
        XCTAssertNil(tracker.update([phone], fallbackPeer: "phone"))
        XCTAssertNil(tracker.update([phone], fallbackPeer: "other", recheckRelay: true))
        var invalid = phone
        invalid.port = 443
        XCTAssertNil(tracker.update([invalid], fallbackPeer: "phone", recheckRelay: true))
        invalid.port = 42_458
        invalid.host = "phone.example.org"
        XCTAssertNil(tracker.update([invalid], fallbackPeer: "phone", recheckRelay: true))
    }

    func testRelayRechecksOnlyTheCurrentPhoneAfterTheLastTransfer() {
        var tracker = LANReturnTracker()
        XCTAssertNil(tracker.update([phone], fallbackPeer: nil))
        XCTAssertNil(tracker.update([phone], fallbackPeer: "phone", recheckRelay: true, transferring: true))
        XCTAssertEqual(tracker.update([phone], fallbackPeer: "phone", recheckRelay: true), phone)
        XCTAssertNil(tracker.update([phone], fallbackPeer: "phone"))

        // Wi-Fi disappears and returns with a new address while the transfer is active.
        var moved = phone
        moved.host = "new.local."
        XCTAssertNil(tracker.update([], fallbackPeer: "phone", transferring: true))
        XCTAssertNil(tracker.update([moved], fallbackPeer: "phone", transferring: true))
        XCTAssertEqual(tracker.update([moved], fallbackPeer: "phone", recheckRelay: true), moved)
        XCTAssertFalse(tracker.contains(phone))
        XCTAssertNil(tracker.update([moved], fallbackPeer: "other", recheckRelay: true))
        XCTAssertNil(tracker.update([], fallbackPeer: "phone", recheckRelay: true))
    }

    func testWrongPeerPortAndNonlocalHostsDoNotTriggerReturn() {
        var tracker = LANReturnTracker()
        XCTAssertNil(tracker.update([phone], fallbackPeer: "other"))
        var candidate = phone
        candidate.port = 443
        XCTAssertNil(tracker.update([candidate], fallbackPeer: "phone"))
        candidate.port = 42_458
        candidate.host = "phone.example.org."
        XCTAssertNil(tracker.update([candidate], fallbackPeer: "phone"))
        candidate.host = nil
        XCTAssertNil(tracker.update([candidate], fallbackPeer: "phone"))
        candidate.host = "phone.local"
        XCTAssertEqual(tracker.update([candidate], fallbackPeer: "phone"), candidate)
    }

    @MainActor
    func testLoopbackCheckMakesNoPairingSessionAndSendsNoBytes() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        defer { listener.cancel() }
        let incoming = LANAvailabilityCheck()
        let outgoing = LANAvailabilityCheck()
        defer { incoming.stop(); outgoing.stop() }
        let ready = expectation(description: "loopback listener ready")
        listener.stateUpdateHandler = { state in
            if case .ready = state { ready.fulfill() }
        }
        listener.newConnectionHandler = { connection in
            DispatchQueue.main.async { incoming.start(connection) }
        }
        listener.start(queue: .main)
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port)
        let client = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
        defer { client.cancel() }
        let closed = expectation(description: "incoming check closed without payload")
        client.start(queue: .main)
        client.receive(minimumIncompleteLength: 1, maximumLength: 1) { data, _, complete, error in
            XCTAssertTrue(data?.isEmpty ?? true)
            XCTAssertTrue(complete || error != nil)
            closed.fulfill()
        }
        await fulfillment(of: [closed], timeout: 5)
        let reachable = expectation(description: "outgoing check ready")
        outgoing.start(NWConnection(host: "127.0.0.1", port: port, using: .tcp)) {
            reachable.fulfill()
        }
        await fulfillment(of: [reachable], timeout: 5)
    }
}
