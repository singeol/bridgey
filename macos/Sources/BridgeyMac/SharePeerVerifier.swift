import BridgeyShareCore
import Darwin
import Foundation
import Network
import Security

protocol SharePeerVerifying: Sendable {
    func isAuthorized(endpoint: NWEndpoint, localPort: UInt16) -> Bool
}

final class LiveSharePeerVerifier: SharePeerVerifying {
    private let hostExpectation: ShareHostExpectation

    init() {
        var selfCode: SecCode?
        var teamID: String?
        if SecCodeCopySelf([], &selfCode) == errSecSuccess, let selfCode {
            var selfStatic: SecStaticCode?
            var infoRef: CFDictionary?
            if SecCodeCopyStaticCode(selfCode, [], &selfStatic) == errSecSuccess,
               let selfStatic,
               SecCodeCopySigningInformation(
                   selfStatic,
                   SecCSFlags(rawValue: kSecCSSigningInformation),
                   &infoRef
               ) == errSecSuccess,
               let info = infoRef as? [String: Any] {
                teamID = info[kSecCodeInfoTeamIdentifier as String] as? String
            }
        }
        let bundleURL = Bundle.main.bundleURL
        let expectedPath: String? = bundleURL.pathExtension == "app"
            ? bundleURL
                .appendingPathComponent("Contents/PlugIns/BridgeyShareExtension.appex/Contents/MacOS/BridgeyShareExtension")
                .resolvingSymlinksInPath()
                .path
            : nil
        hostExpectation = ShareHostExpectation(
            hostTeamIdentifier: teamID,
            expectedExtensionExecutablePath: expectedPath
        )
    }

    func isAuthorized(endpoint: NWEndpoint, localPort: UInt16) -> Bool {
        guard case let .hostPort(host, port) = endpoint,
              case let .ipv4(address) = host,
              address.rawValue == Data([127, 0, 0, 1]),
              localPort > 0 else {
            return false
        }
        guard let pid = Self.findLoopbackPeerPID(clientPort: port.rawValue, serverPort: localPort),
              let identity = Self.inspectPeer(pid: pid) else {
            return false
        }
        return SharePeerPolicy.isAuthorized(peer: identity, expected: hostExpectation)
    }

    private static func findLoopbackPeerPID(clientPort: UInt16, serverPort: UInt16) -> pid_t? {
        let selfPID = getpid()
        let uid = getuid()
        let estimatedBytes = proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)
        guard estimatedBytes > 0 else { return nil }

        let capacity = max(Int(estimatedBytes) / MemoryLayout<pid_t>.stride + 32, 64)
        var pids = [pid_t](repeating: 0, count: capacity)
        let bufferBytes = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let actualBytes = pids.withUnsafeMutableBytes { raw in
            proc_listpids(UInt32(PROC_UID_ONLY), uid, raw.baseAddress, bufferBytes)
        }
        guard actualBytes > 0 else { return nil }

        let pidCount = min(pids.count, Int(actualBytes) / MemoryLayout<pid_t>.stride)
        let loopbackAddr = UInt32(0x7f00_0001).bigEndian

        for pid in pids.prefix(pidCount) where pid > 0 && pid != selfPID {
            let fdBytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard fdBytes > 0 else { continue }

            let fdCapacity = Int(fdBytes) / MemoryLayout<proc_fdinfo>.stride + 8
            var fds = [proc_fdinfo](repeating: proc_fdinfo(), count: fdCapacity)
            let fdsBufferBytes = Int32(fds.count * MemoryLayout<proc_fdinfo>.stride)
            let actualFDBytes = fds.withUnsafeMutableBytes { raw in
                proc_pidinfo(pid, PROC_PIDLISTFDS, 0, raw.baseAddress, fdsBufferBytes)
            }
            guard actualFDBytes > 0 else { continue }

            let fdCount = min(fds.count, Int(actualFDBytes) / MemoryLayout<proc_fdinfo>.stride)
            for fd in fds.prefix(fdCount) where fd.proc_fdtype == PROX_FDTYPE_SOCKET {
                var socketInfo = socket_fdinfo()
                let expectedSize = Int32(MemoryLayout<socket_fdinfo>.stride)
                let size = withUnsafeMutableBytes(of: &socketInfo) { raw in
                    proc_pidfdinfo(pid, fd.proc_fd, PROC_PIDFDSOCKETINFO, raw.baseAddress, expectedSize)
                }
                guard size == expectedSize,
                      socketInfo.psi.soi_family == AF_INET,
                      socketInfo.psi.soi_kind == SOCKINFO_TCP else {
                    continue
                }
                let tcpInfo = socketInfo.psi.soi_proto.pri_tcp
                let ini = tcpInfo.tcpsi_ini
                let localAddr = ini.insi_laddr.ina_46.i46a_addr4.s_addr
                let foreignAddr = ini.insi_faddr.ina_46.i46a_addr4.s_addr
                let localSocketPort = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_lport))
                let foreignSocketPort = UInt16(bigEndian: UInt16(truncatingIfNeeded: ini.insi_fport))
                if tcpInfo.tcpsi_state == TSI_S_ESTABLISHED,
                   localAddr == loopbackAddr,
                   foreignAddr == loopbackAddr,
                   localSocketPort == clientPort,
                   foreignSocketPort == serverPort {
                    return pid
                }
            }
        }
        return nil
    }

    private static func inspectPeer(pid: pid_t) -> SharePeerIdentity? {
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        let executablePath: String? = pathLength > 0
            ? URL(fileURLWithPath: String(cString: pathBuffer)).resolvingSymlinksInPath().path
            : nil

        var guestCode: SecCode?
        let attributes = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &guestCode) == errSecSuccess,
              let guestCode else {
            return SharePeerIdentity(
                signingIdentifier: nil,
                teamIdentifier: nil,
                executablePath: executablePath,
                isSandboxed: false,
                codeValid: false
            )
        }

        let codeValid = SecCodeCheckValidity(guestCode, [], nil) == errSecSuccess
        var staticCode: SecStaticCode?
        var infoRef: CFDictionary?
        guard SecCodeCopyStaticCode(guestCode, [], &staticCode) == errSecSuccess,
              let staticCode,
              SecCodeCopySigningInformation(
                  staticCode,
                  SecCSFlags(rawValue: kSecCSSigningInformation),
                  &infoRef
              ) == errSecSuccess,
              let info = infoRef as? [String: Any] else {
            return SharePeerIdentity(
                signingIdentifier: nil,
                teamIdentifier: nil,
                executablePath: executablePath,
                isSandboxed: false,
                codeValid: codeValid
            )
        }

        let signingIdentifier = info[kSecCodeInfoIdentifier as String] as? String
        let teamIdentifier = info[kSecCodeInfoTeamIdentifier as String] as? String
        let entitlements = info[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
        let isSandboxed = (entitlements?["com.apple.security.app-sandbox"] as? Bool) == true
        let signedExecutablePath = (info[kSecCodeInfoMainExecutable as String] as? URL)?
            .resolvingSymlinksInPath().path
        let executableMatches = executablePath != nil && signedExecutablePath == executablePath

        return SharePeerIdentity(
            signingIdentifier: signingIdentifier,
            teamIdentifier: teamIdentifier,
            executablePath: executablePath,
            isSandboxed: isSandboxed,
            codeValid: codeValid && executableMatches
        )
    }
}
