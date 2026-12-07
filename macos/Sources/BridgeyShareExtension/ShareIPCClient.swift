import AppKit
import BridgeyShareCore
import Foundation

enum ShareIPCClient {
    private enum BootstrapOutcome {
        case sent
        case unverifiableHost
        case failed
    }

    static func fetchStatus(
        autoLaunch: Bool,
        cancellation: ShareUploadCancellation? = nil
    ) async -> Result<(status: ShareStatusResponse, session: ShareAuthSession), ShareClientError> {
        guard let session = ShareAuthSession.generate() else {
            return .failure(.authenticationFailed)
        }
        switch await bootstrapAuth(session: session, activate: false) {
        case .sent:
            break
        case .unverifiableHost:
            return .failure(.hostUnverifiable)
        case .failed:
            return .failure(.authenticationFailed)
        }

        var result = await Task.detached {
            ShareIPCConnectionClient.fetchStatusBlocking(session: session, cancellation: cancellation)
        }.value

        if case let .success(status) = result {
            return .success((status, session))
        }
        if case .failure(.authenticationFailed) = result {
            return .failure(.authenticationFailed)
        }
        if case .failure(.cancelled) = result {
            return .failure(.cancelled)
        }

        guard autoLaunch, shouldRetryAuthBootstrap(result) else {
            return result.map { ($0, session) }
        }

        for _ in 0..<20 {
            if cancellation?.isCancelled == true || Task.isCancelled {
                return .failure(.cancelled)
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            if cancellation?.isCancelled == true || Task.isCancelled {
                return .failure(.cancelled)
            }
            result = await Task.detached {
                ShareIPCConnectionClient.fetchStatusBlocking(session: session, cancellation: cancellation)
            }.value
            if case let .success(status) = result {
                return .success((status, session))
            }
            if case .failure(.authenticationFailed) = result {
                return .failure(.authenticationFailed)
            }
            if !shouldRetryAuthBootstrap(result) {
                break
            }
        }
        return result.map { ($0, session) }
    }

    static func submit(
        session: ShareAuthSession,
        items: [ExtractedShareItem],
        targetDeviceID: String?,
        cancellation: ShareUploadCancellation,
        progress: @escaping @Sendable (Double) -> Void
    ) async -> Result<ShareSubmitResponse, ShareClientError> {
        let uploadItems = items.map { ShareUploadItem(payload: $0.payload, fileURL: $0.localFileURL) }
        var result = await Task.detached {
            ShareIPCConnectionClient.submitBlocking(
                session: session,
                items: uploadItems,
                targetDeviceID: targetDeviceID,
                cancellation: cancellation,
                progress: progress
            )
        }.value

        // If Bridgey.app restarted while the share sheet was open, re-deliver the session secret once.
        guard !cancellation.isCancelled, !Task.isCancelled, shouldRetryAuthBootstrap(result) else {
            return result
        }
        switch await bootstrapAuth(session: session, activate: false) {
        case .sent:
            break
        case .unverifiableHost:
            return .failure(.hostUnverifiable)
        case .failed:
            return .failure(.authenticationFailed)
        }
        for _ in 0..<12 {
            if cancellation.isCancelled || Task.isCancelled {
                return .failure(.cancelled)
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            if cancellation.isCancelled || Task.isCancelled {
                return .failure(.cancelled)
            }
            result = await Task.detached {
                ShareIPCConnectionClient.submitBlocking(
                    session: session,
                    items: uploadItems,
                    targetDeviceID: targetDeviceID,
                    cancellation: cancellation,
                    progress: progress
                )
            }.value
            if !shouldRetryAuthBootstrap(result) {
                break
            }
        }
        return result
    }

    private static func bootstrapAuth(session: ShareAuthSession, activate: Bool) async -> BootstrapOutcome {
        guard let appURL = ShareHostVerifier.verifiedContainingAppURL() else {
            return .unverifiableHost
        }
        guard let authURL = ShareAuthURL.make(session: session) else {
            return .failed
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activate
        configuration.addsToRecentItems = false
        do {
            _ = try await NSWorkspace.shared.open([authURL], withApplicationAt: appURL, configuration: configuration)
            return .sent
        } catch {
            NSLog("SHARE_EXT auth bootstrap failed error=%@", String(describing: error))
            return .failed
        }
    }

    static func openBridgey() {
        guard let appURL = ShareHostVerifier.verifiedContainingAppURL() else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, _ in }
    }

    private static func shouldRetryAuthBootstrap<T>(_ result: Result<T, ShareClientError>) -> Bool {
        switch result {
        case .failure(.unreachable), .failure(.authNotReady):
            return true
        case .success, .failure(.hostUnverifiable), .failure(.authenticationFailed), .failure(.readFailed), .failure(.cancelled), .failure(.failed):
            return false
        }
    }
}
