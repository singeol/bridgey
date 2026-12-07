import CryptoKit
import Foundation
import Security

public enum ShareBase64URL {
    public static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func decode(_ value: String) -> Data? {
        guard !value.isEmpty,
              value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            return nil
        }
        var standard = value
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = standard.count % 4
        if remainder == 1 { return nil }
        if remainder > 0 {
            standard.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: standard)
    }
}

public struct ShareAuthSession: Equatable, Sendable {
    public static let secretByteCount = 32

    public let id: String
    public let secret: Data

    public init?(id: String, secret: Data) {
        guard let parsed = UUID(uuidString: id),
              secret.count == Self.secretByteCount else {
            return nil
        }
        self.id = parsed.uuidString.lowercased()
        self.secret = secret
    }

    public static func generate() -> ShareAuthSession? {
        guard let secret = ShareAuthCrypto.randomBytes(count: secretByteCount) else { return nil }
        return ShareAuthSession(id: UUID().uuidString.lowercased(), secret: secret)
    }
}

public enum ShareAuthURL {
    public static func make(session: ShareAuthSession) -> URL? {
        var components = URLComponents()
        components.scheme = "bridgey"
        components.host = "share-auth"
        components.queryItems = [
            URLQueryItem(name: "id", value: session.id),
            URLQueryItem(name: "key", value: ShareBase64URL.encode(session.secret)),
        ]
        return components.url
    }

    public static func parse(_ url: URL) -> ShareAuthSession? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "bridgey",
              components.host?.lowercased() == "share-auth",
              let items = components.queryItems,
              let id = items.first(where: { $0.name == "id" })?.value,
              let rawKey = items.first(where: { $0.name == "key" })?.value,
              let secret = ShareBase64URL.decode(rawKey) else {
            return nil
        }
        return ShareAuthSession(id: id, secret: secret)
    }
}

public enum ShareAuthCrypto {
    public static let nonceByteCount = 32
    private static let hostDomain = Data("bridgey-share-host-v1\0".utf8)
    private static let clientDomain = Data("bridgey-share-client-v1\0".utf8)
    private static let separator = Data([0])

    public static func randomBytes(count: Int) -> Data? {
        guard count > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else { return nil }
        return Data(bytes)
    }

    public static func randomNonce() -> Data? {
        randomBytes(count: nonceByteCount)
    }

    public static func hostProof(secret: Data, sessionID: String, clientNonce: Data, serverNonce: Data) -> Data {
        let key = SymmetricKey(data: secret)
        let message = transcript(domain: hostDomain, sessionID: sessionID, clientNonce: clientNonce, serverNonce: serverNonce)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: key))
    }

    public static func clientProof(secret: Data, sessionID: String, clientNonce: Data, serverNonce: Data) -> Data {
        let key = SymmetricKey(data: secret)
        let message = transcript(domain: clientDomain, sessionID: sessionID, clientNonce: clientNonce, serverNonce: serverNonce)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: key))
    }

    public static func verifyHostProof(
        _ proof: Data,
        secret: Data,
        sessionID: String,
        clientNonce: Data,
        serverNonce: Data
    ) -> Bool {
        let key = SymmetricKey(data: secret)
        let message = transcript(domain: hostDomain, sessionID: sessionID, clientNonce: clientNonce, serverNonce: serverNonce)
        return HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: message, using: key)
    }

    public static func verifyClientProof(
        _ proof: Data,
        secret: Data,
        sessionID: String,
        clientNonce: Data,
        serverNonce: Data
    ) -> Bool {
        let key = SymmetricKey(data: secret)
        let message = transcript(domain: clientDomain, sessionID: sessionID, clientNonce: clientNonce, serverNonce: serverNonce)
        return HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: message, using: key)
    }

    public static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= a ^ b
        }
        return diff == 0
    }

    private static func transcript(domain: Data, sessionID: String, clientNonce: Data, serverNonce: Data) -> Data {
        var data = Data(capacity: domain.count + sessionID.utf8.count + clientNonce.count + serverNonce.count + 2)
        data.append(domain)
        data.append(contentsOf: sessionID.utf8)
        data.append(separator)
        data.append(clientNonce)
        data.append(separator)
        data.append(serverNonce)
        return data
    }
}

public final class ShareAuthStore {
    private struct StoredSession {
        let session: ShareAuthSession
        let createdAt: Date
        let expiresAt: Date
        var usedClientNonces: Set<Data> = []
    }

    private let ttl: TimeInterval
    private let maxSessions: Int
    private let maxNoncesPerSession: Int
    private var entries: [String: StoredSession] = [:]

    public init(
        ttl: TimeInterval = 300,
        maxSessions: Int = 16,
        maxNoncesPerSession: Int = 64
    ) {
        self.ttl = ttl
        self.maxSessions = max(1, maxSessions)
        self.maxNoncesPerSession = max(1, maxNoncesPerSession)
    }

    public func register(_ session: ShareAuthSession, now: Date = Date()) {
        pruneExpired(now: now)
        entries[session.id] = StoredSession(
            session: session,
            createdAt: now,
            expiresAt: now.addingTimeInterval(ttl)
        )
        while entries.count > maxSessions {
            if let oldest = entries.min(by: { $0.value.createdAt < $1.value.createdAt })?.key {
                entries.removeValue(forKey: oldest)
            } else {
                break
            }
        }
    }

    public func beginHandshake(
        hello: ShareAuthHello,
        now: Date = Date()
    ) -> (challenge: ShareAuthChallenge, expectedClientProof: Data)? {
        pruneExpired(now: now)
        let sessionID = hello.sessionID.lowercased()
        guard var stored = entries[sessionID],
              let clientNonce = ShareBase64URL.decode(hello.clientNonce),
              clientNonce.count == ShareAuthCrypto.nonceByteCount,
              stored.usedClientNonces.count < maxNoncesPerSession,
              !stored.usedClientNonces.contains(clientNonce),
              let serverNonce = ShareAuthCrypto.randomNonce() else {
            return nil
        }
        stored.usedClientNonces.insert(clientNonce)
        entries[sessionID] = stored

        let hostProof = ShareAuthCrypto.hostProof(
            secret: stored.session.secret,
            sessionID: stored.session.id,
            clientNonce: clientNonce,
            serverNonce: serverNonce
        )
        let expectedClientProof = ShareAuthCrypto.clientProof(
            secret: stored.session.secret,
            sessionID: stored.session.id,
            clientNonce: clientNonce,
            serverNonce: serverNonce
        )
        let challenge = ShareAuthChallenge(
            serverNonce: ShareBase64URL.encode(serverNonce),
            hostProof: ShareBase64URL.encode(hostProof)
        )
        return (challenge, expectedClientProof)
    }

    public func verifyConfirm(_ confirm: ShareAuthConfirm, expectedClientProof: Data) -> Bool {
        guard let decoded = ShareBase64URL.decode(confirm.clientProof) else { return false }
        return ShareAuthCrypto.constantTimeEqual(decoded, expectedClientProof)
    }

    private func pruneExpired(now: Date) {
        entries = entries.filter { $0.value.expiresAt > now }
    }
}
