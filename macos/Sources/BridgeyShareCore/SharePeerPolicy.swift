import Foundation

public struct SharePeerIdentity: Equatable, Sendable {
    public let signingIdentifier: String?
    public let teamIdentifier: String?
    public let executablePath: String?
    public let isSandboxed: Bool
    public let codeValid: Bool

    public init(
        signingIdentifier: String?,
        teamIdentifier: String?,
        executablePath: String?,
        isSandboxed: Bool,
        codeValid: Bool
    ) {
        self.signingIdentifier = signingIdentifier
        self.teamIdentifier = teamIdentifier
        self.executablePath = executablePath
        self.isSandboxed = isSandboxed
        self.codeValid = codeValid
    }
}

public struct ShareHostExpectation: Equatable, Sendable {
    public let extensionIdentifier: String
    public let hostTeamIdentifier: String?
    public let expectedExtensionExecutablePath: String?

    public init(
        extensionIdentifier: String = "dev.bridgey.mac.ShareExtension",
        hostTeamIdentifier: String?,
        expectedExtensionExecutablePath: String?
    ) {
        self.extensionIdentifier = extensionIdentifier
        self.hostTeamIdentifier = hostTeamIdentifier
        self.expectedExtensionExecutablePath = expectedExtensionExecutablePath
    }
}

public enum SharePeerPolicy {
    public static func isAuthorized(peer: SharePeerIdentity, expected: ShareHostExpectation) -> Bool {
        guard peer.codeValid,
              peer.isSandboxed,
              peer.signingIdentifier == expected.extensionIdentifier else {
            return false
        }
        if let hostTeam = expected.hostTeamIdentifier, !hostTeam.isEmpty {
            guard peer.teamIdentifier == hostTeam else { return false }
            if let expectedPath = expected.expectedExtensionExecutablePath, !expectedPath.isEmpty {
                return peer.executablePath == expectedPath
            }
            return true
        }
        // Ad-hoc builds lack a Team ID: require matching nil team and the host bundle's embedded extension path.
        guard peer.teamIdentifier == nil,
              let expectedPath = expected.expectedExtensionExecutablePath,
              !expectedPath.isEmpty else {
            return false
        }
        return peer.executablePath == expectedPath
    }
}
