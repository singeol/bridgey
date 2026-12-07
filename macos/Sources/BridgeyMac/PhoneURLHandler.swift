import AppKit
import BridgeyShareCore
import Foundation

func phoneNumberFromTelURL(_ value: String) -> String? {
    guard value.lowercased().hasPrefix("tel:") else { return nil }
    var number = String(value.dropFirst(4))
    if number.hasPrefix("//") { number.removeFirst(2) }
    guard let decoded = number.removingPercentEncoding else { return nil }
    return normalizedPhoneNumber(decoded)
}

final class PendingPhoneCallRouter {
    private var onCall: ((String) -> Void)?
    private var pendingNumbers: [String] = []

    func configure(onCall: @escaping (String) -> Void) {
        self.onCall = onCall
        let queued = pendingNumbers
        pendingNumbers.removeAll()
        queued.forEach(onCall)
    }

    func receive(_ value: String) {
        guard let number = phoneNumberFromTelURL(value) else { return }
        if let onCall {
            onCall(number)
        } else if pendingNumbers.count < 8 {
            pendingNumbers.append(number)
        }
    }
}

final class PendingShareAuthRouter {
    private var onShareAuth: ((ShareAuthSession) -> Void)?
    private var pendingSessions: [ShareAuthSession] = []

    func configure(onShareAuth: @escaping (ShareAuthSession) -> Void) {
        self.onShareAuth = onShareAuth
        let queued = pendingSessions
        pendingSessions.removeAll()
        queued.forEach(onShareAuth)
    }

    func receive(_ url: URL) {
        guard let session = ShareAuthURL.parse(url) else { return }
        if let onShareAuth {
            onShareAuth(session)
        } else {
            if pendingSessions.count >= 16 {
                pendingSessions.removeFirst()
            }
            pendingSessions.append(session)
        }
    }
}

@MainActor
final class PhoneURLHandler: NSObject, NSApplicationDelegate {
    private let router = PendingPhoneCallRouter()
    private let shareAuthRouter = PendingShareAuthRouter()

    func configure(
        onCall: @escaping (String) -> Void,
        onShareAuth: @escaping (ShareAuthSession) -> Void = { _ in }
    ) {
        router.configure(onCall: onCall)
        shareAuthRouter.configure(onShareAuth: onShareAuth)
    }

    func application(_: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.scheme?.lowercased() == "bridgey" {
                shareAuthRouter.receive(url)
            } else {
                router.receive(url.absoluteString)
            }
        }
    }
}
