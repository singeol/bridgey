import CBridgeyKEM
import CryptoKit
import Foundation

// A single mandatory suite. The signed publicKey strings contain the entire
// offer and answer, including the version and the two ML-KEM contributions.
enum HybridHandshake {
    static let version = 3
    private static let prefix = "v3-p256-mlkem768:"
    private static let pointBytes = 65
    typealias Material = (code: String, key: Data)

    private static func share(_ key: P256.KeyAgreement.PrivateKey, _ kem: [UInt8]) -> String {
        prefix + (key.publicKey.x963Representation + Data(kem)).base64EncodedString()
    }

    private static func parse(_ wire: String, size: Int) throws -> (point: Data, kem: [UInt8]) {
        let length = 4 * ((pointBytes + size + 2) / 3)
        guard wire.utf8.count == prefix.utf8.count + length, wire.hasPrefix(prefix) else {
            throw ProtocolCryptoError.invalidInput
        }
        let encoded = String(wire.dropFirst(prefix.count))
        guard let raw = Data(base64Encoded: encoded), raw.count == pointBytes + size,
              raw.first == 4, raw.base64EncodedString() == encoded else {
            throw ProtocolCryptoError.invalidInput
        }
        return (raw.prefix(pointBytes), Array(raw.suffix(size)))
    }

    final class Offer {
        let wire: String
        private var ec: P256.KeyAgreement.PrivateKey?
        private var sk = [UInt8](repeating: 0, count: Int(BridgeyPrivateBytes))

        init() throws {
            let key = P256.KeyAgreement.PrivateKey()
            var pk = [UInt8](repeating: 0, count: Int(BridgeyPublicBytes))
            guard bridgey_keypair(&pk, &sk) == 0 else {
                clear(&sk)
                throw ProtocolCryptoError.invalidInput
            }
            ec = key
            wire = share(key, pk)
        }

        deinit { clear(&sk) }

        func finish(answer: String, sessionID: String) throws -> Material {
            guard let key = ec else { throw ProtocolCryptoError.invalidInput }
            ec = nil
            defer { clear(&sk) }
            let peer = try parse(answer, size: Int(BridgeyCiphertextBytes))
            var secret = [UInt8](repeating: 0, count: Int(BridgeySecretBytes))
            defer { clear(&secret) }
            guard bridgey_decapsulate(&secret, peer.kem, sk) == 0 else { throw ProtocolCryptoError.invalidInput }
            return try derive(key, peer.point, secret, sessionID, wire, answer)
        }
    }

    static func respond(to offer: String, sessionID: String) throws -> (wire: String, material: Material) {
        let peer = try parse(offer, size: Int(BridgeyPublicBytes))
        let key = P256.KeyAgreement.PrivateKey()
        var ct = [UInt8](repeating: 0, count: Int(BridgeyCiphertextBytes))
        var secret = [UInt8](repeating: 0, count: Int(BridgeySecretBytes))
        defer { clear(&secret) }
        guard bridgey_encapsulate(&ct, &secret, peer.kem) == 0 else { throw ProtocolCryptoError.invalidInput }
        let answer = share(key, ct)
        return (answer, try derive(key, peer.point, secret, sessionID, offer, answer))
    }

    private static func clear(_ bytes: inout [UInt8]) {
        bytes.withUnsafeMutableBytes { bridgey_clear($0.baseAddress, $0.count) }
    }

    // Fixed-width secrets in P-256, ML-KEM order. The final four HKDF bytes
    // are for the displayed code only and never become part of the AES key.
    static func derive(_ key: P256.KeyAgreement.PrivateKey, _ point: Data, _ kem: [UInt8],
                       _ sessionID: String, _ offer: String, _ answer: String) throws -> Material {
        guard kem.count == 32 else { throw ProtocolCryptoError.invalidInput }
        let remote = try P256.KeyAgreement.PublicKey(x963Representation: point)
        let shared = try key.sharedSecretFromKeyAgreement(with: remote)
        var input = shared.withUnsafeBytes { Array($0) }
        input.append(contentsOf: kem)
        defer { clear(&input) }
        let context = ["bridgey-pairing-v3", sessionID, offer, answer].joined(separator: "\0")
        let output = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: input),
            salt: Data(SHA256.hash(data: Data(context.utf8))), info: Data("bridgey-session-v3".utf8),
            outputByteCount: 36)
        return output.withUnsafeBytes { bytes in
            let value = bytes.suffix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            return (String(format: "%06d", value % 1_000_000), Data(bytes.prefix(32)))
        }
    }

    static func transcript(_ id: String, _ offererTag: String, _ answererTag: String,
                           _ offer: String, _ answer: String) -> Data {
        Data(["bridgey-auth-v3", id, offererTag, answererTag, offer, answer].joined(separator: "\0").utf8)
    }
}
