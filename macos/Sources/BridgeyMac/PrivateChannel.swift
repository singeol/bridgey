import CryptoKit
import Foundation

// Wire format matches PrivateChannel.kt. A 12-byte nonce is exactly 16
// Base64 characters, so neither field needs a separator or an extra header.
struct PrivateChannel {
    static let wireLimit = 96 * 1024
    private let sendKey: Data
    private let receiveKey: Data

    private static func derive(_ key: Data, _ label: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(("bridgey-v2\0" + label).utf8),
                                              using: SymmetricKey(data: key)))
    }

    init(sessionKey: Data, initiator: Bool) {
        sendKey = Self.derive(sessionKey, initiator ? "offerer" : "answerer")
        receiveKey = Self.derive(sessionKey, initiator ? "answerer" : "offerer")
    }

    func tag(id: String, publicKey: String, local: Bool) -> String {
        Self.derive(local ? sendKey : receiveKey, "tag\0\(id)\0\(publicKey)").base64EncodedString()
    }

    func seal(_ frame: Data) throws -> Data {
        guard (1...maximumProtocolFrameBytes).contains(frame.count) else { throw PairingError.invalidMessage }
        let box = try encrypt(frame, key: sendKey)
        return Data((box.nonce + box.ciphertext).utf8)
    }

    func open(_ line: Data) throws -> Data {
        guard (40...Self.wireLimit).contains(line.count) else { throw PairingError.invalidMessage }
        let data = try decrypt(nonce: String(decoding: line.prefix(16), as: UTF8.self),
                               ciphertext: String(decoding: line.dropFirst(16), as: UTF8.self), key: receiveKey)
        guard (1...maximumProtocolFrameBytes).contains(data.count) else { throw PairingError.invalidMessage }
        return data
    }
}
