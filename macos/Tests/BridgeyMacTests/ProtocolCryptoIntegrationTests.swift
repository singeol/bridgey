import CryptoKit
import Foundation
import XCTest
@testable import BridgeyMac

final class ProtocolCryptoIntegrationTests: XCTestCase {
    private lazy var vector: [String: String] = loadVector()

    func testNearbyTapOnlyMatchesSelectedNewPhoneAndItsVerifiedKey() throws {
        let id = "550e8400-e29b-41d4-a716-446655440000"
        let old = "Lq4FEd9OWOxzjsH4ZhpGh2JpwLVTT7+ZOvDNwjtUlJw="
        XCTAssertEqual(NearbySelection.fingerprint(of: "test-signing-key"), old)
        let alias = "9ac20760-4017-4e16-a953-11682437ed49"
        let fp = NearbySelection.hint(alias, id, "test-signing-key")
        XCTAssertNotEqual(old, fp)
        XCTAssertNotEqual(fp, NearbySelection.hint(id, id, "test-signing-key"))
        func peer(_ platform: String, _ fingerprint: String?) -> DiscoveredPeer {
            var attributes = ["id": Data(alias.utf8), "platform": Data(platform.utf8)]
            attributes["pairfp"] = fingerprint.map { Data($0.utf8) }
            var result = DiscoveryTXTRecord.parse(serviceName: "demo", attributes: attributes)
            result.port = 42458
            return result
        }
        var phone = peer("android", fp)
        let selected = try XCTUnwrap(NearbySelection(tap: phone, trusted: []))
        XCTAssertTrue(selected.matches(deviceID: id, verifiedKey: "test-signing-key"))
        XCTAssertFalse(selected.matches(deviceID: id, verifiedKey: "different-key"))
        XCTAssertFalse(selected.matches(deviceID: "550e8400-e29b-41d4-a716-446655440001", verifiedKey: "test-signing-key"))
        phone.deviceIDHint = id
        XCTAssertNil(NearbySelection(tap: phone, trusted: [id]))
        phone.port = 80
        XCTAssertNil(NearbySelection(tap: phone, trusted: []))
        XCTAssertNil(NearbySelection(tap: peer("macos", fp), trusted: []))
        for invalid in [nil, "bogus", fp + "=", String(repeating: "!", count: 44)] {
            XCTAssertNil(NearbySelection(tap: peer("android", invalid), trusted: []))
        }
    }

    func testPrivateDiscoveryAndBothWireDirections() throws {
        let v = loadVector("privacy-v2")
        let id = "550e8400-e29b-41d4-a716-446655440000"
        let alias = "9ac20760-4017-4e16-a953-11682437ed49"
        let pub = "test-signing-key"
        XCTAssertEqual(NearbySelection.hint(alias, id, pub), v["hint"])
        let key = Data((0..<32).map(UInt8.init))
        for initiator in [true, false] {
            let channel = PrivateChannel(sessionKey: key, initiator: initiator)
            let other = PrivateChannel(sessionKey: key, initiator: !initiator)
            let role = initiator ? "offerer" : "answerer"
            XCTAssertEqual(channel.tag(id: id, publicKey: pub, local: true), v[role + "Tag"])
            XCTAssertEqual(other.tag(id: id, publicKey: pub, local: false), v[role + "Tag"])
            let frame = Data(try XCTUnwrap(v[role + "Frame"]).utf8)
            XCTAssertEqual(try other.open(frame), Data("Bridgey test".utf8))
            XCTAssertThrowsError(try channel.open(frame))
            XCTAssertThrowsError(try other.open(Data("plaintext".utf8)))
            let full = Data(repeating: 65, count: maximumProtocolFrameBytes)
            let wire = try channel.seal(full)
            XCTAssertLessThanOrEqual(wire.count, PrivateChannel.wireLimit)
            XCTAssertEqual(try other.open(wire), full)
            XCTAssertThrowsError(try channel.seal(full + Data([1])))
        }
    }

    func testStableReleaseChecks() throws {
        XCTAssertFalse(try ReleaseVersion.newer(tag: "v0.6.0", installed: "0.7.0-alpha.11"))
        XCTAssertTrue(try ReleaseVersion.newer(tag: "v0.7.0", installed: "0.7.0-alpha.11"))
        XCTAssertFalse(try ReleaseVersion.newer(tag: "v0.7.0", installed: "0.7.0"))
        XCTAssertTrue(try ReleaseVersion.newer(tag: "v0.10.0", installed: "0.9.9"))
        for bad in ["v0.7.0-rc.3", "v2.00.3", "https://example.com/", "1.2.3", "v1.2.3\n"] {
            XCTAssertThrowsError(try ReleaseVersion.newer(tag: bad, installed: "0.7.0"))
        }
    }

    func testPreviousReleaseKeyMatchesTheFrozenFixture() throws {
        let a = try P256.KeyAgreement.PrivateKey(rawRepresentation: data("privateKeyA"))
        let material = try legacyMaterial07(privateKey: a, remoteKey: required("publicKeyB"), sessionID: required("sessionId"))
        XCTAssertEqual(material.key, data("expectedKey"))
        XCTAssertEqual(material.code, required("expectedCode"))
    }

    func testMacMatchesSharedPairingVectorInBothDirections() throws {
        let a = try P256.KeyAgreement.PrivateKey(rawRepresentation: data("privateKeyA"))
        let b = try P256.KeyAgreement.PrivateKey(rawRepresentation: data("privateKeyB"))
        let expected = loadVector("hybrid-v3")
        let secret = (0..<32).map(UInt8.init)
        let fromA = try HybridHandshake.derive(a, data("publicKeyB"), secret, required("sessionId"), "offer", "answer")
        let fromB = try HybridHandshake.derive(b, data("publicKeyA"), secret, required("sessionId"), "offer", "answer")
        XCTAssertEqual(fromA.code, expected["expectedCode"])
        XCTAssertEqual(fromA.code, fromB.code)
        XCTAssertEqual(fromA.key.base64EncodedString(), expected["expectedKey"])
        XCTAssertEqual(fromA.key, fromB.key)
    }

    func testHybridSharesAreFreshMandatoryAndSingleUse() throws {
        let id = required("sessionId")
        let first = try HybridHandshake.Offer()
        let other = try HybridHandshake.Offer()
        XCTAssertNotEqual(first.wire, other.wire)
        let reply = try HybridHandshake.respond(to: first.wire, sessionID: id)
        let client = try first.finish(answer: reply.wire, sessionID: id)
        XCTAssertEqual(reply.material.key, client.key)
        XCTAssertEqual(reply.material.code, client.code)
        XCTAssertThrowsError(try first.finish(answer: reply.wire, sessionID: id))
        XCTAssertNotEqual(try other.finish(answer: reply.wire, sessionID: id).key, client.key)
        for invalid in [required("publicKeyA"), reply.wire, String(first.wire.dropLast()),
                        first.wire.replacingOccurrences(of: "v3-", with: "v2-"), first.wire + "="] {
            XCTAssertThrowsError(try HybridHandshake.respond(to: invalid, sessionID: id))
        }
        XCTAssertThrowsError(try HybridHandshake.Offer().finish(answer: required("publicKeyB"), sessionID: id))
        let third = try HybridHandshake.Offer()
        let remote = try HybridHandshake.respond(to: third.wire, sessionID: id)
        XCTAssertNotEqual(try third.finish(answer: remote.wire, sessionID: id + "x").key, remote.material.key)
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

    func testRelaySetupRequiresAnExactApprovalForThisRequest() {
        func result(_ value: String) -> RelaySetupResult {
            RelaySetupResult(response: Data(value.utf8), request: "current")
        }
        XCTAssertEqual(result("relay1:current:yes"), .accepted)
        XCTAssertEqual(result("relay1:current:configured"), .alreadyConfigured)
        for response in ["relay1:current:no", "relay1:old:yes", "relay1:old:configured",
                         "relay1:current:yes:configured", "relay1:current:unknown", ""] {
            XCTAssertEqual(result(response), .declined)
        }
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

    func testRelayPasteAcceptsOnlyACompleteSetupCode() {
        let token = String(repeating: "1", count: 64)
        let code = "bridgey1:relay.example.org:\(token)"
        XCTAssertEqual(RelayCodeField.setupCode(from: " \(code)\r\n"), code)
        for invalid in ["", "copied text", "bridgey1:relay.example.org:", code + ":extra",
                        code + "\n" + code, "bridgey1:127.0.0.1:\(token)", String(repeating: " ", count: 513) + code] {
            XCTAssertNil(RelayCodeField.setupCode(from: invalid))
        }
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
        XCTAssertEqual(invite.content, "https://bridgey.ai/pair/#1:\(invite.token):10.0.0.1")
        let link = try XCTUnwrap(URLComponents(string: invite.content))
        XCTAssertNil(link.query)
        XCTAssertEqual(link.path, "/pair/")
        XCTAssertEqual(link.fragment, "1:\(invite.token):10.0.0.1")
        XCTAssertNotNil(invite.image)
    }

    private func loadVector(_ filename: String = "crypto-v1") -> [String: String] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../../protocol/test-vectors/\(filename).properties")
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
