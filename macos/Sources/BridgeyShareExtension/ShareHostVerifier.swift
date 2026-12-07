import AppKit
import BridgeyShareCore
import Foundation
import Security

enum ShareHostVerifier {
    static let hostBundleIdentifier = "dev.bridgey.mac"

    static func containingAppURL(for extensionBundleURL: URL = Bundle.main.bundleURL) -> URL? {
        let resolvedExtension = extensionBundleURL.resolvingSymlinksInPath()
        guard resolvedExtension.pathExtension == "appex" else { return nil }
        let pluginsDir = resolvedExtension.deletingLastPathComponent()
        guard pluginsDir.lastPathComponent == "PlugIns" else { return nil }
        let contentsDir = pluginsDir.deletingLastPathComponent()
        guard contentsDir.lastPathComponent == "Contents" else { return nil }
        let appURL = contentsDir.deletingLastPathComponent()
        guard appURL.pathExtension == "app" else { return nil }
        return appURL
    }

    static func verifiedContainingAppURL() -> URL? {
        guard let appURL = containingAppURL() else { return nil }
        let resolvedAppPath = appURL.resolvingSymlinksInPath().path

        // App Sandbox permits reading host bundles inside /Applications/, enabling static signature checks.
        if resolvedAppPath.hasPrefix("/Applications/") {
            var selfCode: SecCode?
            var selfTeamID: String?
            if SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode {
                var selfStatic: SecStaticCode?
                var selfInfoRef: CFDictionary?
                if SecCodeCopyStaticCode(selfCode, [], &selfStatic) == errSecSuccess,
                   let selfStatic,
                   SecCodeCopySigningInformation(
                       selfStatic,
                       SecCSFlags(rawValue: kSecCSSigningInformation),
                       &selfInfoRef
                   ) == errSecSuccess,
                   let selfInfo = selfInfoRef as? [String: Any] {
                    selfTeamID = selfInfo[kSecCodeInfoTeamIdentifier as String] as? String
                }
            }

            var hostStatic: SecStaticCode?
            guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &hostStatic) == errSecSuccess,
                  let hostStatic else {
                return nil
            }

            let codeValid = SecStaticCodeCheckValidity(hostStatic, [], nil) == errSecSuccess
            var hostInfoRef: CFDictionary?
            guard SecCodeCopySigningInformation(
                hostStatic,
                SecCSFlags(rawValue: kSecCSSigningInformation),
                &hostInfoRef
            ) == errSecSuccess,
                  let hostInfo = hostInfoRef as? [String: Any] else {
                return nil
            }

            let identity = ShareHostIdentity(
                signingIdentifier: hostInfo[kSecCodeInfoIdentifier as String] as? String,
                teamIdentifier: hostInfo[kSecCodeInfoTeamIdentifier as String] as? String,
                bundlePath: resolvedAppPath,
                codeValid: codeValid
            )
            let expected = ShareExtensionExpectation(
                hostIdentifier: hostBundleIdentifier,
                extensionTeamIdentifier: selfTeamID,
                expectedHostBundlePath: resolvedAppPath
            )
            return ShareHostPolicy.isAuthorized(host: identity, expected: expected) ? appURL : nil
        }

        // Outside /Applications/, App Sandbox denies direct file-read of the parent .app bundle.
        // Confirm via LaunchServices / RunningApplication that our exact containing .app is registered as dev.bridgey.mac,
        // and rely on direct target delivery (withApplicationAt:) + mutual HMAC challenge-response.
        let registeredMatches = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: hostBundleIdentifier)
            .contains { $0.resolvingSymlinksInPath().path == resolvedAppPath }
        let runningMatches = NSRunningApplication.runningApplications(withBundleIdentifier: hostBundleIdentifier)
            .contains { $0.bundleURL?.resolvingSymlinksInPath().path == resolvedAppPath }
        return (registeredMatches || runningMatches) ? appURL : nil
    }
}
