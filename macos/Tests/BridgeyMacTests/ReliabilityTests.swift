import Foundation
import Network
import XCTest
@testable import BridgeyMac

final class ReliabilityTests: XCTestCase {
    func testBinaryBlockLimitsAndMetadata() throws {
        let data = Data(repeating: 10, count: BlockFrame.maximum)
        var message = PairingMessage(kind: "files.chunk", sessionId: "s", messageId: "m",
                                     transferId: "t", sequence: 3, block: data)
        let wire = try BlockFrame.encode(message)
        let result = try BlockFrame.decode(wire)
        XCTAssertEqual(result.block, data)
        XCTAssertEqual(result.sequence, 3)
        XCTAssertThrowsError(try decodeProtocolMessage(JSONEncoder().encode(message)))
        message.block = data + Data([1])
        XCTAssertThrowsError(try BlockFrame.encode(message))
        message.block = Data()
        XCTAssertThrowsError(try BlockFrame.encode(message))
    }

    func testMalformedAndOversizedFramesAreRejected() throws {
        XCTAssertThrowsError(try decodeProtocolMessage(Data("{}".utf8)))
        XCTAssertThrowsError(try decodeProtocolMessage(Data(repeating: 0x78, count: maximumProtocolFrameBytes + 1)))
        let longSession = Data((#"{"kind":"features.update","sessionId":""# + String(repeating: "x", count: 129) + #""}"#).utf8)
        XCTAssertThrowsError(try decodeProtocolMessage(longSession))
        let valid = Data(#"{"kind":"features.update","sessionId":"session"}"#.utf8)
        XCTAssertEqual(try decodeProtocolMessage(valid).kind, "features.update")
    }

    func testReconnectBackoffIsBounded() {
        XCTAssertEqual((0...6).map(reconnectDelay), [1, 2, 4, 8, 16, 30, 30])
    }

    func testHeartbeatTimeoutRequiresNegotiatedSupport() {
        let now = Date(timeIntervalSince1970: 100)
        XCTAssertFalse(heartbeatExpired(supported: false, lastReceivedAt: .distantPast, now: now))
        XCTAssertFalse(heartbeatExpired(supported: true, lastReceivedAt: Date(timeIntervalSince1970: 80), now: now))
        XCTAssertTrue(heartbeatExpired(supported: true, lastReceivedAt: Date(timeIntervalSince1970: 70), now: now))
    }

    func testRouteButtonsStayAvailableBetweenRetriesAndAfterFailure() {
        let states: [PairingState] = [.idle, .connecting("Phone"), .idle, .connecting("Phone"), .failed("Offline")]
        for state in states {
            XCTAssertTrue(state.allowsRouteChoice(checkingLAN: false, bluetoothBusy: false, transferring: false))
            XCTAssertFalse(state.allowsRouteChoice(checkingLAN: false, bluetoothBusy: true, transferring: false))
        }
    }

    func testChoiceCannotPreemptVerificationHealthySessionOrTransfer() {
        let active = PairingState.connected(deviceID: "test", peerName: "Phone")
        XCTAssertFalse(active.allowsRouteChoice(checkingLAN: false, bluetoothBusy: false, transferring: false))
        XCTAssertTrue(active.allowsRouteChoice(checkingLAN: true, bluetoothBusy: false, transferring: false))
        XCTAssertFalse(active.allowsRouteChoice(checkingLAN: true, bluetoothBusy: false, transferring: true))
        let verification = PairingState.verification(peerName: "Phone", code: "123456")
        XCTAssertFalse(verification.allowsRouteChoice(checkingLAN: true, bluetoothBusy: false, transferring: false))
    }

    func testVisibleQRReservesIncomingOfferForTheDisplayedCode() throws {
        let code = try XCTUnwrap(LocalInvitation(addresses: ["10.0.0.1"]))
        let id = "qr:" + code.token
        XCTAssertTrue(LocalInvitation.allowsOffer(nil, invitation: nil))
        XCTAssertFalse(LocalInvitation.allowsOffer(nil, invitation: code))
        XCTAssertFalse(LocalInvitation.allowsOffer("regular", invitation: code) { code.addresses })
        XCTAssertFalse(LocalInvitation.allowsOffer("qr:other", invitation: code) { code.addresses })
        XCTAssertTrue(LocalInvitation.allowsOffer(id, invitation: code) { code.addresses })
        XCTAssertFalse(LocalInvitation.allowsOffer(id, invitation: nil))
    }

    func testRejectedIntroLeavesDisplayedCodeForTheNextConnection() throws {
        let invite = try XCTUnwrap(LocalInvitation(addresses: ["10.0.0.1"]))
        let id = "qr:" + invite.token
        func incoming() -> Session {
            let session = Session(connection: NWConnection(host: "127.0.0.1", port: 42458, using: .tcp),
                                  peerName: "Phone")
            session.id = UUID().uuidString.lowercased()
            return session
        }
        for token in [nil, "qr:stale"] {
            let retry = incoming()
            var failed = false
            retry.onFailure = { failed = true }
            XCTAssertFalse(retry.acceptIncomingIntro(token, invitation: invite) { invite.addresses })
            XCTAssertFalse(failed)
            XCTAssertNil(retry.invitationID)
        }
        XCTAssertFalse(incoming().acceptIncomingIntro(id, invitation: invite) { ["10.0.0.2"] })
        let scan = incoming()
        XCTAssertTrue(scan.acceptIncomingIntro(id, invitation: invite) { invite.addresses })
        XCTAssertEqual(scan.invitationID, id)
        XCTAssertFalse(scan.awaitingLANIntro)
        XCTAssertFalse(incoming().acceptIncomingIntro(id, invitation: nil))
        XCTAssertTrue(incoming().acceptIncomingIntro(nil, invitation: nil))
    }

    func testClosingQRCanDropAnIncomingOfferUntilItsIntroArrives() {
        let offer = Session(connection: NWConnection(host: "127.0.0.1", port: 42458, using: .tcp),
                            peerName: "Phone")
        XCTAssertTrue(offer.awaitingLANIntro)
        offer.id = UUID().uuidString.lowercased()
        XCTAssertTrue(offer.awaitingLANIntro)
        offer.initiatedLocally = true
        XCTAssertFalse(offer.awaitingLANIntro)
        offer.initiatedLocally = false
        offer.remoteTag = "recognized"
        XCTAssertFalse(offer.awaitingLANIntro)
    }

    func testLANProbeNeedsTwoUnansweredChecksAndReopeningCannotExtendIt() {
        var probe = LANResponseProbe()
        XCTAssertTrue(probe.begin(direct: true, supported: true, transferring: false))
        XCTAssertEqual(probe.phase?.timeout, 2)
        XCTAssertFalse(probe.timedOut())
        XCTAssertEqual(probe.phase, .retrying)
        XCTAssertFalse(probe.begin(direct: true, supported: true, transferring: false))
        XCTAssertEqual(probe.phase?.timeout, 6)
        XCTAssertTrue(probe.timedOut())
        XCTAssertNil(probe.phase)
    }

    func testLANReplyOrSessionChangeCancelsEitherDeadline() {
        var probe = LANResponseProbe()
        for retry in [false, true] {
            XCTAssertTrue(probe.begin(direct: true, supported: true, transferring: false))
            if retry { XCTAssertFalse(probe.timedOut()) }
            probe.reset()
            XCTAssertFalse(probe.timedOut())
            XCTAssertNil(probe.phase)
        }
    }

    func testLANProbeSkipsOtherTransportsLegacyPeersAndFileTransfers() {
        var probe = LANResponseProbe()
        XCTAssertFalse(probe.begin(direct: false, supported: true, transferring: false))
        XCTAssertFalse(probe.begin(direct: true, supported: false, transferring: false))
        XCTAssertFalse(probe.begin(direct: true, supported: true, transferring: true))
        XCTAssertNil(probe.phase)
    }

    func testLocalNetworkPermissionErrorsAreRecognized() {
        XCTAssertTrue(localNetworkPermissionDenied(.posix(.EACCES)))
        XCTAssertTrue(localNetworkPermissionDenied(.dns(-65570)))
        XCTAssertFalse(localNetworkPermissionDenied(.posix(.ECONNREFUSED)))
    }

    func testInterruptedTransferBecomesHistoryEntry() {
        let transfer = FileTransferRow(
            id: "transfer",
            name: "file",
            status: "Receiving",
            active: true,
            startedAt: Date(timeIntervalSince1970: 1),
            retryable: false
        )

        let recovered = recoverInterruptedTransfers([transfer.id: transfer])

        XCTAssertFalse(recovered[transfer.id]!.active)
        XCTAssertEqual(recovered[transfer.id]!.status, "Transfer interrupted — reconnect to retry")
    }
}
