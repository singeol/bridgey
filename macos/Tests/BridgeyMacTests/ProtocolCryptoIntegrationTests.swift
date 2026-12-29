import CryptoKit
import Foundation
import XCTest
@testable import BridgeyMac

final class ProtocolCryptoIntegrationTests: XCTestCase {
    private lazy var vector: [String: String] = loadVector()

    func testMacMatchesSharedPairingVectorInBothDirections() throws {
        let a = try P256.KeyAgreement.PrivateKey(rawRepresentation: data("privateKeyA"))
        let b = try P256.KeyAgreement.PrivateKey(rawRepresentation: data("privateKeyB"))
        let fromA = try pairingMaterial(
            privateKey: a,
            remoteKey: required("publicKeyB"),
            sessionID: required("sessionId")
        )
        let fromB = try pairingMaterial(
            privateKey: b,
            remoteKey: required("publicKeyA"),
            sessionID: required("sessionId")
        )

        XCTAssertEqual(fromA.code, required("expectedCode"))
        XCTAssertEqual(fromA.code, fromB.code)
        XCTAssertEqual(fromA.key, data("expectedKey"))
        XCTAssertEqual(fromA.key, fromB.key)
    }

    func testMacMatchesSharedProofAndAesGCMVector() throws {
        let key = data("expectedKey")
        let proof = confirmationProof(
            key: key,
            sessionID: required("sessionId"),
            deviceID: required("deviceId"),
            identityKey: required("identityKey")
        )
        XCTAssertEqual(proof, required("expectedConfirmationProof"))
        XCTAssertTrue(verifyConfirmationProof(
            proof,
            key: key,
            sessionID: required("sessionId"),
            deviceID: required("deviceId"),
            identityKey: required("identityKey")
        ))
        XCTAssertFalse(verifyConfirmationProof(
            proof,
            key: key,
            sessionID: required("sessionId") + "-tampered",
            deviceID: required("deviceId"),
            identityKey: required("identityKey")
        ))

        let plaintext = try decrypt(
            nonce: required("aesNonce"),
            ciphertext: required("aesCiphertext"),
            key: key
        )
        XCTAssertEqual(String(data: plaintext, encoding: .utf8), required("aesPlaintext"))
        var tampered = data("aesCiphertext")
        tampered[tampered.index(before: tampered.endIndex)] ^= 1
        XCTAssertThrowsError(try decrypt(
            nonce: required("aesNonce"),
            ciphertext: tampered.base64EncodedString(),
            key: key
        ))
    }

    func testRelayOpensSharedFrameAndLimitsActions() throws {
        let fields = ["peer": "mac", "host": "relay.example.org",
                      "access": String(repeating: "a", count: 64), "key": required("expectedKey")]
        let config = try JSONDecoder().decode(RelayConfiguration.self, from: JSONEncoder().encode(fields))
        let wire = (data("aesNonce") + data("aesCiphertext")).base64EncodedData()
        XCTAssertEqual(try config.open(wire), Data(required("aesPlaintext").utf8))
        let large = Data(repeating: 97, count: maximumProtocolFrameBytes)
        let line = try config.seal(large)
        XCTAssertLessThan(line.count, 96 * 1024)
        XCTAssertEqual(try config.open(line), large)
        XCTAssertThrowsError(try config.open(line.dropLast(4)))
        XCTAssertThrowsError(try config.seal(large + Data([1])))
        XCTAssertEqual(RelayConfiguration.features, [.clipboard, .ping, .battery])
        XCTAssertTrue(RelayConfiguration.kinds.isDisjoint(with: ["files.offer", "quick.request", "relay.offer"]))
    }

    func testRelaySetupKeepsKeyOffServer() throws {
        let token = String(repeating: "1", count: 64)
        for host in ["http://example.org", "localhost", "a.local", "127.0.0.1", "evil.example:443", "a..com"] {
            XCTAssertNil(RelayConfiguration(code: "bridgey1:\(host):\(token)", peer: "peer"))
        }
        let code = "bridgey1:relay.example.org:\(token)"
        let config = try XCTUnwrap(RelayConfiguration(code: code, peer: "peer"))
        XCTAssertEqual(config.hello, Data("BRIDGEY1 M \(token)\n".utf8))
        let other = try XCTUnwrap(RelayConfiguration(code: code, peer: "peer"))
        XCTAssertNotEqual(config.invitation, other.invitation)
        XCTAssertThrowsError(try other.open(config.seal(Data("test".utf8))))
    }

    func testLocalInvitationExpiresAndTracksNetwork() throws {
        XCTAssertNil(LocalInvitation(addresses: []))
        let invite = try XCTUnwrap(LocalInvitation(addresses: ["10.0.0.1"], now: 0))
        let id = "qr:" + invite.token
        XCTAssertTrue(invite.accepts(id, on: invite.addresses, now: 89))
        XCTAssertFalse(invite.accepts(id, on: invite.addresses, now: 90))
        XCTAssertFalse(invite.accepts(id, on: ["10.0.0.2"], now: 0))
        XCTAssertFalse(invite.accepts("qr:wrong", on: invite.addresses, now: 0))
        XCTAssertEqual(invite.content, "bridgey:pair:1:\(invite.token):10.0.0.1")
        XCTAssertNotNil(invite.image)
    }

    private func loadVector() -> [String: String] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../../protocol/test-vectors/crypto-v1.properties")
            .standardizedFileURL
        let content = try! String(contentsOf: url, encoding: .utf8)
        return Dictionary(uniqueKeysWithValues: content.split(whereSeparator: { $0.isNewline }).map { line in
            let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return (String(pair[0]), String(pair[1]))
        })
    }

    private func required(_ key: String) -> String {
        guard let value = vector[key] else { XCTFail("Missing test vector property: \(key)"); return "" }
        return value
    }

    private func data(_ key: String) -> Data {
        guard let value = Data(base64Encoded: required(key)) else {
            XCTFail("Invalid base64 test vector property: \(key)")
            return Data()
        }
        return value
    }
}
