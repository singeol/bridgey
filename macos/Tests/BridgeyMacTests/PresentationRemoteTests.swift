import Carbon
import XCTest
@testable import BridgeyMac

final class PresentationRemoteTests: XCTestCase {
    func testGrantRevocationAndDelayedPermissionReply() throws {
        var remote = PresentationRemote()
        XCTAssertFalse(featureEnabledByLegacyPeer(.presentation))
        XCTAssertNil(remote.beginAuthorization(playerRunning: false))
        let cancelled = try XCTUnwrap(remote.beginAuthorization(playerRunning: true))
        XCTAssertNil(remote.beginAuthorization(playerRunning: true))
        XCTAssertNil(remote.grant)
        remote = PresentationRemote()
        remote.finishAuthorization(cancelled, permitted: true)
        XCTAssertNil(remote.grant)

        let denied = try XCTUnwrap(remote.beginAuthorization(playerRunning: true))
        remote.finishAuthorization(denied, permitted: false)
        XCTAssertEqual(remote.state, .needsPermission)
        let allowed = try XCTUnwrap(remote.beginAuthorization(playerRunning: true))
        remote.finishAuthorization(allowed, permitted: true)
        let oldGrant = try XCTUnwrap(remote.grant)
        remote = PresentationRemote()
        let renewed = try XCTUnwrap(remote.beginAuthorization(playerRunning: true))
        remote.finishAuthorization(renewed, permitted: true)
        XCTAssertNil(remote.command(action: "next", grant: oldGrant, now: 1))
    }

    func testOnlyFourRateLimitedCommandsForTheActiveGrant() throws {
        var remote = PresentationRemote()
        let attempt = try XCTUnwrap(remote.beginAuthorization(playerRunning: true))
        remote.finishAuthorization(attempt, permitted: true)
        let grant = try XCTUnwrap(remote.grant)
        XCTAssertNil(remote.command(action: "next", grant: "", now: 1))
        XCTAssertNil(remote.command(action: "open", grant: grant, now: 1))
        XCTAssertEqual(remote.command(action: "start", grant: grant, now: 1), .start)
        XCTAssertNil(remote.command(action: "next", grant: grant, now: 1.24))
        XCTAssertEqual(remote.command(action: "next", grant: grant, now: 1.25), .next)
        XCTAssertEqual(remote.command(action: "previous", grant: grant, now: 1.5), .previous)
        XCTAssertEqual(remote.command(action: "stop", grant: grant, now: 1.75), .stop)
        var sequences = QuickRequestSequence()
        XCTAssertTrue(sequences.accept(feature: "presentation", sequence: 1))
        XCTAssertFalse(sequences.accept(feature: "presentation", sequence: 1))
    }

    func testKeynoteEventsUseTheScriptingDictionaryAndFrontDocument() throws {
        let expected: [(KeynoteAction, UInt32, UInt32)] = [
            (.start, 0x4B6E7374, 0x706C6159), (.stop, 0x4B6E7374, 0x73746F50),
            (.previous, 0x4B6E7463, 0x73746542), (.next, 0x4B6E7463, 0x73746546)
        ]
        for (command, eventClass, eventID) in expected {
            let event = try XCTUnwrap(command.event(target: .currentProcess()))
            XCTAssertEqual(event.eventClass, eventClass)
            XCTAssertEqual(event.eventID, eventID)
            let document = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))
            if command == .start || command == .stop {
                XCTAssertEqual(document?.descriptorType, typeObjectSpecifier)
                XCTAssertEqual(document?.forKeyword(AEKeyword(keyAEDesiredClass))?.typeCodeValue, OSType(cDocument))
                XCTAssertEqual(document?.forKeyword(AEKeyword(keyAEKeyData))?.int32Value, 1)
            } else {
                XCTAssertNil(document)
            }
        }
    }
}
