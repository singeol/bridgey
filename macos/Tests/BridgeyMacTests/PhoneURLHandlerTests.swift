import Foundation
import XCTest
@testable import BridgeyMac
import BridgeyShareCore

final class PhoneURLHandlerTests: XCTestCase {
    func testExtractsValidatedNumberFromTelURL() {
        XCTAssertEqual(phoneNumberFromTelURL("tel:+79991234567"), "+79991234567")
        XCTAssertEqual(phoneNumberFromTelURL("TEL:%2B7%20(999)%20123-45-67"), "+79991234567")
        XCTAssertEqual(phoneNumberFromTelURL("tel://12345"), "12345")
    }

    func testRejectsNonPhoneAndDialCommands() {
        XCTAssertNil(phoneNumberFromTelURL("https://bridgey.dev"))
        XCTAssertNil(phoneNumberFromTelURL("bridgey://wake"))
        XCTAssertNil(phoneNumberFromTelURL("tel:*100%23"))
        XCTAssertNil(phoneNumberFromTelURL("tel:+1-555-CALL-NOW"))
    }

    func testQueuesAColdLaunchURLUntilCallHandlingIsConfigured() {
        let router = PendingPhoneCallRouter()
        var received: [String] = []

        router.receive("tel:%2B79991234567")
        XCTAssertTrue(received.isEmpty)

        router.configure { received.append($0) }
        XCTAssertEqual(received, ["+79991234567"])

        router.receive("tel:12345")
        XCTAssertEqual(received, ["+79991234567", "12345"])
    }

    func testShareAuthURLRoundTripAndValidation() throws {
        let session = try XCTUnwrap(ShareAuthSession(
            id: "11111111-1111-1111-1111-111111111111",
            secret: Data(repeating: 0xAB, count: ShareAuthSession.secretByteCount)
        ))
        let url = try XCTUnwrap(ShareAuthURL.make(session: session))
        XCTAssertEqual(ShareAuthURL.parse(url), session)

        XCTAssertNil(ShareAuthURL.parse(try XCTUnwrap(URL(string: "bridgey://wake"))))
        XCTAssertNil(ShareAuthURL.parse(try XCTUnwrap(URL(string: "https://bridgey.dev/share-auth?id=11111111-1111-1111-1111-111111111111&key=abc"))))
        XCTAssertNil(ShareAuthURL.parse(try XCTUnwrap(URL(string: "bridgey://share-auth?id=not-a-uuid&key=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"))))
        XCTAssertNil(ShareAuthURL.parse(try XCTUnwrap(URL(string: "bridgey://share-auth?id=11111111-1111-1111-1111-111111111111&key=c2hvcnQ"))))
    }

    func testQueuesColdLaunchShareAuthUntilConfigured() throws {
        let router = PendingShareAuthRouter()
        let session = try XCTUnwrap(ShareAuthSession.generate())
        let url = try XCTUnwrap(ShareAuthURL.make(session: session))
        var received: [ShareAuthSession] = []

        router.receive(url)
        XCTAssertTrue(received.isEmpty)

        router.configure { received.append($0) }
        XCTAssertEqual(received, [session])

        let second = try XCTUnwrap(ShareAuthSession.generate())
        router.receive(try XCTUnwrap(ShareAuthURL.make(session: second)))
        XCTAssertEqual(received, [session, second])
    }
}
