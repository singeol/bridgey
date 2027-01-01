import CryptoKit
import Foundation

// Snapshot only existing pins. New pairings and completed hybrid sessions
// are never eligible, including after relaunch or fresh discovery.
struct Migration07 {
    var defaults = UserDefaults.standard
    private let start = "bridgey.migration07.start"
    private func key(_ id: String) -> String { "bridgey.migration07.pin." + id }

    func seed(_ pins: [MacTrustedDevice], now: Date = Date()) {
        guard defaults.object(forKey: start) == nil else { return }
        defaults.set(now, forKey: start)
        for pin in pins {
            defaults.set(NearbySelection.fingerprint(of: pin.identityKey), forKey: key(pin.id))
        }
    }

    func permits(_ id: String, _ pin: String?, now: Date = Date()) -> Bool {
        guard let pin, let date = defaults.object(forKey: start) as? Date,
              (0..<2592000).contains(now.timeIntervalSince(date)) else { return false }
        return defaults.string(forKey: key(id)) == NearbySelection.fingerprint(of: pin)
    }

    func retire(_ id: String) { defaults.removeObject(forKey: key(id)) }
}

// Frozen build 55 initiator. Never reached from an incoming offer or retry.
func legacyMaterial07(
    privateKey: P256.KeyAgreement.PrivateKey,
    remoteKey: String,
    sessionID: String
) throws -> (code: String, key: Data) {
    guard let data = Data(base64Encoded: remoteKey), data.count == 65, data.first == 4 else { throw ProtocolCryptoError.invalidInput }
    let publicKey = try P256.KeyAgreement.PublicKey(x963Representation: data)
    let secret = try privateKey.sharedSecretFromKeyAgreement(with: publicKey)
    let salt = Data(SHA256.hash(data: Data(sessionID.utf8)))
    let key = secret.hkdfDerivedSymmetricKey(
        using: SHA256.self,
        salt: salt,
        sharedInfo: Data("bridgey-pairing-v1".utf8),
        outputByteCount: 32
    )
    let bytes = key.withUnsafeBytes { Array($0.prefix(4)) }
    let value = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) |
        (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
    return (String(format: "%06d", value % 1_000_000), key.withUnsafeBytes { Data($0) })
}
