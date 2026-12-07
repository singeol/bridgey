import Foundation
import Network
import XCTest
@testable import BridgeyMac
import BridgeyShareCore

private struct StubPeerVerifier: SharePeerVerifying {
    let allowed: Bool

    func isAuthorized(endpoint: NWEndpoint, localPort: UInt16) -> Bool {
        allowed
    }
}

final class ShareExtensionTests: XCTestCase {
    func testFrameRoundTripAndPartialReads() throws {
        let frame = ShareIPCFrame(kind: .statusResponse, payload: Data("hello".utf8))
        let encoded = frame.encode()
        var buffer = ShareIPCFrameBuffer()
        buffer.append(encoded.prefix(7))
        XCTAssertNil(try buffer.nextFrame())
        buffer.append(encoded.dropFirst(7))
        XCTAssertEqual(try buffer.nextFrame(), frame)
        XCTAssertNil(try buffer.nextFrame())
    }

    func testMultipleFramesInOneRead() throws {
        var buffer = ShareIPCFrameBuffer()
        buffer.append(
            ShareIPCFrame(kind: .statusRequest).encode()
                + ShareIPCFrame(kind: .uploadFinish, payload: Data([1])).encode()
        )
        XCTAssertEqual(try buffer.nextFrame()?.kind, .statusRequest)
        XCTAssertEqual(try buffer.nextFrame()?.kind, .uploadFinish)
    }

    func testRejectsHTTPAndBadHeaders() {
        var http = ShareIPCFrameBuffer()
        http.append(Data("GET / HTTP/1.1\r\n".utf8))
        XCTAssertThrowsError(try http.nextFrame()) { XCTAssertEqual($0 as? ShareIPCFrameError, .invalidMagic) }

        var version = ShareIPCFrameBuffer()
        var bytes = ShareIPCFrame(kind: .statusRequest).encode()
        bytes[4] = 9
        version.append(bytes)
        XCTAssertThrowsError(try version.nextFrame()) { XCTAssertEqual($0 as? ShareIPCFrameError, .unsupportedVersion) }

        var oversized = ShareIPCFrameBuffer()
        var big = Data(ShareIPC.magic) + Data([ShareIPC.version, ShareIPCFrameKind.shareRequest.rawValue])
        big.append(contentsOf: [0x00, 0x10, 0x00, 0x00])
        oversized.append(big)
        XCTAssertThrowsError(try oversized.nextFrame()) { XCTAssertEqual($0 as? ShareIPCFrameError, .frameTooLarge) }
    }

    func testUploadChunkCoding() {
        let payload = encodeUploadChunk(itemIndex: 3, data: Data([9, 8, 7]))
        let decoded = decodeUploadChunk(payload)
        XCTAssertEqual(decoded?.itemIndex, 3)
        XCTAssertEqual(decoded?.data, Data([9, 8, 7]))
        XCTAssertNil(decodeUploadChunk(Data([0, 1])))
    }

    func testProtocolRejectsRawFilePathKinds() {
        let legacyFileJSON = Data(#"{"targetDeviceID":null,"items":[{"kind":"file","path":"/etc/passwd"}]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(ShareSubmitRequest.self, from: legacyFileJSON))

        let legacyFolderJSON = Data(#"{"targetDeviceID":null,"items":[{"kind":"folder","path":"/Users/test"}]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(ShareSubmitRequest.self, from: legacyFolderJSON))
    }

    func testFileNameSanitizingAndWebURLValidation() {
        XCTAssertEqual(SharePathClassifier.sanitizeFileName("../../etc/passwd"), "passwd")
        XCTAssertEqual(SharePathClassifier.sanitizeFileName(""), "SharedFile")
        XCTAssertEqual(SharePathClassifier.sanitizeFileName("..."), "SharedFile")
        XCTAssertEqual(SharePathClassifier.sanitizeFileName("a\u{01}b:c.txt"), "abc.txt")
        let long = String(repeating: "a", count: 400) + ".png"
        let result = SharePathClassifier.sanitizeFileName(long)
        XCTAssertLessThanOrEqual(result.utf8.count, 200)
        XCTAssertTrue(result.hasSuffix(".png"))

        XCTAssertEqual(SharePathClassifier.validatedWebURL(" https://example.com/a?b=1 "), "https://example.com/a?b=1")
        XCTAssertNil(SharePathClassifier.validatedWebURL("file:///etc/passwd"))
        XCTAssertNil(SharePathClassifier.validatedWebURL("https://u:p@example.com"))
        XCTAssertNil(SharePathClassifier.validatedWebURL("https://exa mple.com"))
        XCTAssertNil(SharePathClassifier.validatedWebURL("javascript:alert(1)"))
    }

    func testPeerVerificationPolicyEnforcesExtensionIdentitySandboxAndTeam() {
        let expectedSigned = ShareHostExpectation(
            hostTeamIdentifier: "TEAM123456",
            expectedExtensionExecutablePath: "/Applications/Bridgey.app/Contents/PlugIns/BridgeyShareExtension.appex/Contents/MacOS/BridgeyShareExtension"
        )
        let validSigned = SharePeerIdentity(
            signingIdentifier: "dev.bridgey.mac.ShareExtension",
            teamIdentifier: "TEAM123456",
            executablePath: "/Applications/Bridgey.app/Contents/PlugIns/BridgeyShareExtension.appex/Contents/MacOS/BridgeyShareExtension",
            isSandboxed: true,
            codeValid: true
        )
        XCTAssertTrue(SharePeerPolicy.isAuthorized(peer: validSigned, expected: expectedSigned))

        XCTAssertFalse(SharePeerPolicy.isAuthorized(
            peer: SharePeerIdentity(
                signingIdentifier: "com.other.app",
                teamIdentifier: "TEAM123456",
                executablePath: validSigned.executablePath,
                isSandboxed: true,
                codeValid: true
            ),
            expected: expectedSigned
        ))
        XCTAssertFalse(SharePeerPolicy.isAuthorized(
            peer: SharePeerIdentity(
                signingIdentifier: "dev.bridgey.mac.ShareExtension",
                teamIdentifier: "OTHERTEAM1",
                executablePath: validSigned.executablePath,
                isSandboxed: true,
                codeValid: true
            ),
            expected: expectedSigned
        ))
        XCTAssertFalse(SharePeerPolicy.isAuthorized(
            peer: SharePeerIdentity(
                signingIdentifier: "dev.bridgey.mac.ShareExtension",
                teamIdentifier: "TEAM123456",
                executablePath: validSigned.executablePath,
                isSandboxed: false,
                codeValid: true
            ),
            expected: expectedSigned
        ))
        XCTAssertFalse(SharePeerPolicy.isAuthorized(
            peer: SharePeerIdentity(
                signingIdentifier: "dev.bridgey.mac.ShareExtension",
                teamIdentifier: "TEAM123456",
                executablePath: validSigned.executablePath,
                isSandboxed: true,
                codeValid: false
            ),
            expected: expectedSigned
        ))

        let expectedAdHoc = ShareHostExpectation(
            hostTeamIdentifier: nil,
            expectedExtensionExecutablePath: "/Applications/Bridgey.app/Contents/PlugIns/BridgeyShareExtension.appex/Contents/MacOS/BridgeyShareExtension"
        )
        let validAdHoc = SharePeerIdentity(
            signingIdentifier: "dev.bridgey.mac.ShareExtension",
            teamIdentifier: nil,
            executablePath: "/Applications/Bridgey.app/Contents/PlugIns/BridgeyShareExtension.appex/Contents/MacOS/BridgeyShareExtension",
            isSandboxed: true,
            codeValid: true
        )
        XCTAssertTrue(SharePeerPolicy.isAuthorized(peer: validAdHoc, expected: expectedAdHoc))
        XCTAssertFalse(SharePeerPolicy.isAuthorized(
            peer: SharePeerIdentity(
                signingIdentifier: "dev.bridgey.mac.ShareExtension",
                teamIdentifier: nil,
                executablePath: "/tmp/Spoofed.appex/Contents/MacOS/BridgeyShareExtension",
                isSandboxed: true,
                codeValid: true
            ),
            expected: expectedAdHoc
        ))
        XCTAssertFalse(SharePeerPolicy.isAuthorized(
            peer: validAdHoc,
            expected: ShareHostExpectation(hostTeamIdentifier: nil, expectedExtensionExecutablePath: nil)
        ))
    }

    @MainActor
    func testLiveShareIPCServerRejectsUnauthorizedClientProcess() async throws {
        let server = ShareIPCServer(
            port: 0,
            peerVerifier: LiveSharePeerVerifier(),
            statusProvider: { ShareStatusResponse(devices: [], selectedDeviceID: nil) },
            shareHandler: { _ in XCTFail("Unauthorized client must not reach shareHandler"); return ShareSubmitResponse(status: .rejected, message: "denied") }
        )
        let port = try await startServer(server)
        defer { server.stop() }

        let response = try await Task.detached {
            Self.sendFrame(port: port, frame: ShareIPCFrame(kind: .statusRequest))
        }.value
        XCTAssertNil(response)
    }

    @MainActor
    func testAuthorizedServerStreamsOnlyUserSelectedBytesIntoStaging() async throws {
        var receivedFiles: [URL] = []
        var receivedBytes = Data()
        let server = ShareIPCServer(
            port: 0,
            peerVerifier: StubPeerVerifier(allowed: true),
            statusProvider: { ShareStatusResponse(devices: [], selectedDeviceID: nil) },
            shareHandler: { request in
                receivedFiles = request.fileURLs
                if let first = request.fileURLs.first {
                    receivedBytes = (try? Data(contentsOf: first)) ?? Data()
                }
                request.cleanupTempFiles()
                return ShareSubmitResponse(status: .accepted, message: "ok")
            }
        )
        let port = try await startServer(server)
        defer { server.stop() }

        let payloadBytes = Data("user-selected-bytes".utf8)
        let submit = try JSONEncoder().encode(ShareSubmitRequest(
            targetDeviceID: nil,
            items: [ShareItemPayload(kind: .streamedFile, displayName: "../../secret/note.txt", size: Int64(payloadBytes.count))]
        ))
        let result = try await Task.detached {
            Self.streamFile(port: port, requestData: submit, fileData: payloadBytes)
        }.value

        XCTAssertEqual(result?.status, .accepted)
        XCTAssertEqual(receivedFiles.count, 1)
        XCTAssertEqual(receivedFiles.first?.lastPathComponent, "note.txt")
        XCTAssertEqual(receivedBytes, payloadBytes)
    }

    func testOutgoingQueueRetainsChosenDeviceAcrossReconnects() {
        let deviceA = "11111111-1111-1111-1111-111111111111"
        let deviceB = "22222222-2222-2222-2222-222222222222"
        var queue = FileSendQueue<OutgoingQueuedFile>()
        queue.enqueue(id: "a1", item: OutgoingQueuedFile(url: URL(fileURLWithPath: "/tmp/a1.txt"), deviceID: deviceA))
        queue.enqueue(id: "a2", item: OutgoingQueuedFile(url: URL(fileURLWithPath: "/tmp/a2.txt"), deviceID: deviceA))
        queue.enqueue(id: "a3", item: OutgoingQueuedFile(url: URL(fileURLWithPath: "/tmp/a3.txt"), deviceID: deviceA))
        queue.enqueue(id: "b1", item: OutgoingQueuedFile(url: URL(fileURLWithPath: "/tmp/b1.txt"), deviceID: deviceB))

        // Start a1 on device A, then simulate disconnect during a1.
        XCTAssertEqual(queue.startNext(where: { $0.deviceID == deviceA })?.id, "a1")
        XCTAssertTrue(queue.finish(id: "a1"))

        // Reconnect to device B: only b1 may start; a2 and a3 remain queued for device A.
        XCTAssertEqual(queue.startNext(where: { $0.deviceID == deviceB })?.id, "b1")
        XCTAssertTrue(queue.finish(id: "b1"))
        XCTAssertNil(queue.startNext(where: { $0.deviceID == deviceB }))
        XCTAssertEqual(queue.pendingIDs(where: { $0.deviceID == deviceA }), ["a2", "a3"])

        // Reconnect to device A: a2 and a3 resume in order.
        XCTAssertEqual(queue.startNext(where: { $0.deviceID == deviceA })?.id, "a2")
        XCTAssertTrue(queue.finish(id: "a2"))
        XCTAssertEqual(queue.startNext(where: { $0.deviceID == deviceA })?.id, "a3")
        XCTAssertTrue(queue.finish(id: "a3"))
        XCTAssertTrue(queue.isEmpty)
    }

    func testRemovingQueuedFilesForOneDeviceLeavesOtherDevicesIntact() {
        let deviceA = "11111111-1111-1111-1111-111111111111"
        let deviceB = "22222222-2222-2222-2222-222222222222"
        var queue = FileSendQueue<OutgoingQueuedFile>()
        queue.enqueue(id: "a1", item: OutgoingQueuedFile(url: URL(fileURLWithPath: "/tmp/a1.txt"), deviceID: deviceA))
        queue.enqueue(id: "b1", item: OutgoingQueuedFile(url: URL(fileURLWithPath: "/tmp/b1.txt"), deviceID: deviceB))

        XCTAssertEqual(queue.removePending(where: { $0.deviceID == deviceA }), ["a1"])
        XCTAssertEqual(queue.pendingIDs, ["b1"])
        XCTAssertEqual(queue.startNext(where: { $0.deviceID == deviceB })?.id, "b1")
    }

    func testPendingShareMatchingExpiryAndTrim() {
        let queue = [
            PendingShareEntry(targetDeviceID: "b", payload: 1),
            PendingShareEntry(targetDeviceID: nil, payload: 2),
        ]
        let devices = [
            PendingShareDevice(id: "a", name: "A", ready: true),
            PendingShareDevice(id: "b", name: "B", ready: false),
        ]
        let matches = matchingPendingShares(queue: queue, connections: devices, selectedDeviceID: nil)
        XCTAssertEqual(matches.map(\.entry.payload), [2])
        XCTAssertEqual(matches.first?.device.id, "a")

        let now = Date()
        let aged = [
            PendingShareEntry(targetDeviceID: nil, payload: 1, createdAt: now.addingTimeInterval(-pendingShareTTL - 1)),
            PendingShareEntry(targetDeviceID: nil, payload: 2, createdAt: now),
        ]
        let parts = partitionExpiredPendingShares(queue: aged, now: now)
        XCTAssertEqual(parts.expired.map(\.payload), [1])
        XCTAssertEqual(parts.active.map(\.payload), [2])
        let trimmed = trimPendingShares(queue: aged, maxSize: 1)
        XCTAssertEqual(trimmed.kept.map(\.payload), [2])
        XCTAssertEqual(trimmed.evicted.map(\.payload), [1])
    }

    @MainActor
    private func startServer(_ server: ShareIPCServer) async throws -> UInt16 {
        let port: UInt16? = await withCheckedContinuation { continuation in
            server.start { assignedPort in
                continuation.resume(returning: assignedPort)
            }
        }
        return try XCTUnwrap(port)
    }

    private static func connect(port: UInt16) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)
        let ok = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard ok == 0 else {
            Darwin.close(fd)
            return nil
        }
        return fd
    }

    private static func sendAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            var offset = 0
            while offset < data.count {
                let n = Darwin.send(fd, raw.baseAddress!.advanced(by: offset), data.count - offset, 0)
                if n <= 0 { return false }
                offset += n
            }
            return true
        }
    }

    private static func readFrame(fd: Int32, buffer: inout ShareIPCFrameBuffer) -> ShareIPCFrame? {
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            if let frame = try? buffer.nextFrame() { return frame }
            let n = Darwin.recv(fd, &chunk, chunk.count, 0)
            if n <= 0 { return nil }
            buffer.append(Data(chunk[0..<n]))
        }
    }

    private static func sendFrame(port: UInt16, frame: ShareIPCFrame) -> ShareIPCFrame? {
        guard let fd = connect(port: port) else { return nil }
        defer { Darwin.close(fd) }
        guard sendAll(fd: fd, data: frame.encode()) else { return nil }
        var buffer = ShareIPCFrameBuffer()
        return readFrame(fd: fd, buffer: &buffer)
    }

    private static func streamFile(port: UInt16, requestData: Data, fileData: Data) -> ShareSubmitResponse? {
        guard let fd = connect(port: port) else { return nil }
        defer { Darwin.close(fd) }
        guard sendAll(fd: fd, data: ShareIPCFrame(kind: .shareRequest, payload: requestData).encode()) else { return nil }
        var buffer = ShareIPCFrameBuffer()
        guard let first = readFrame(fd: fd, buffer: &buffer),
              let need = try? JSONDecoder().decode(ShareSubmitResponse.self, from: first.payload),
              need.status == .needUpload,
              let token = need.uploadToken,
              sendAll(fd: fd, data: ShareIPCFrame(kind: .uploadChunk, payload: encodeUploadChunk(itemIndex: 0, data: fileData)).encode()),
              let finish = try? JSONEncoder().encode(ShareUploadFinishRequest(uploadToken: token)),
              sendAll(fd: fd, data: ShareIPCFrame(kind: .uploadFinish, payload: finish).encode()),
              let finalFrame = readFrame(fd: fd, buffer: &buffer) else {
            return nil
        }
        return try? JSONDecoder().decode(ShareSubmitResponse.self, from: finalFrame.payload)
    }
}
