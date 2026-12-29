import Foundation
import Network
import XCTest
@testable import BridgeyMac

final class LANReturnTests: XCTestCase {
    private let phone = DiscoveredPeer(serviceName: "test", deviceIDHint: "phone", deviceNameHint: "Phone",
                                       platformHint: "android", protocolVersionHint: 1,
                                       host: "phone.local.", port: 42_458)

    func testOnlyNewlyResolvedBluetoothPeerCanTriggerReturn() {
        var tracker = LANReturnTracker()
        XCTAssertNil(tracker.update([phone], bluetoothPeer: nil))
        XCTAssertNil(tracker.update([phone], bluetoothPeer: "phone"))
        XCTAssertNil(tracker.update([], bluetoothPeer: "phone"))
        XCTAssertEqual(tracker.update([phone], bluetoothPeer: "phone"), phone)
        XCTAssertNil(tracker.update([phone], bluetoothPeer: "phone"))
        XCTAssertTrue(tracker.contains(phone))
        XCTAssertNil(tracker.update([], bluetoothPeer: "phone"))
        XCTAssertFalse(tracker.contains(phone))
    }

    func testWrongPeerPortAndNonlocalHostsDoNotTriggerReturn() {
        var tracker = LANReturnTracker()
        XCTAssertNil(tracker.update([phone], bluetoothPeer: "other"))
        var candidate = phone
        candidate.port = 443
        XCTAssertNil(tracker.update([candidate], bluetoothPeer: "phone"))
        candidate.port = 42_458
        candidate.host = "phone.example.org."
        XCTAssertNil(tracker.update([candidate], bluetoothPeer: "phone"))
        candidate.host = nil
        XCTAssertNil(tracker.update([candidate], bluetoothPeer: "phone"))
        candidate.host = "phone.local"
        XCTAssertEqual(tracker.update([candidate], bluetoothPeer: "phone"), candidate)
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
