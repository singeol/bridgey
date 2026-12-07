import Darwin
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

private final class ScriptedByteReader: ShareUploadByteReader {
    private let step: () throws -> Data?

    init(step: @escaping () throws -> Data?) {
        self.step = step
    }

    func read(upToCount count: Int) throws -> Data? {
        try step()
    }

    func close() {}
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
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

    func testHostVerificationPolicyEnforcesAppIdentityTeamAndBundlePath() {
        let expectedSigned = ShareExtensionExpectation(
            extensionTeamIdentifier: "TEAM123456",
            expectedHostBundlePath: "/Applications/Bridgey.app"
        )
        let validHost = ShareHostIdentity(
            signingIdentifier: "dev.bridgey.mac",
            teamIdentifier: "TEAM123456",
            bundlePath: "/Applications/Bridgey.app",
            codeValid: true
        )
        XCTAssertTrue(ShareHostPolicy.isAuthorized(host: validHost, expected: expectedSigned))
        XCTAssertFalse(ShareHostPolicy.isAuthorized(
            host: ShareHostIdentity(signingIdentifier: "com.evil.app", teamIdentifier: "TEAM123456", bundlePath: "/Applications/Bridgey.app", codeValid: true),
            expected: expectedSigned
        ))
        XCTAssertFalse(ShareHostPolicy.isAuthorized(
            host: ShareHostIdentity(signingIdentifier: "dev.bridgey.mac", teamIdentifier: "OTHERTEAM1", bundlePath: "/Applications/Bridgey.app", codeValid: true),
            expected: expectedSigned
        ))
        XCTAssertFalse(ShareHostPolicy.isAuthorized(
            host: ShareHostIdentity(signingIdentifier: "dev.bridgey.mac", teamIdentifier: "TEAM123456", bundlePath: "/Applications/Bridgey.app", codeValid: false),
            expected: expectedSigned
        ))

        let expectedAdHoc = ShareExtensionExpectation(
            extensionTeamIdentifier: nil,
            expectedHostBundlePath: "/Applications/Bridgey.app"
        )
        XCTAssertTrue(ShareHostPolicy.isAuthorized(
            host: ShareHostIdentity(signingIdentifier: "dev.bridgey.mac", teamIdentifier: nil, bundlePath: "/Applications/Bridgey.app", codeValid: true),
            expected: expectedAdHoc
        ))
        XCTAssertFalse(ShareHostPolicy.isAuthorized(
            host: ShareHostIdentity(signingIdentifier: "dev.bridgey.mac", teamIdentifier: nil, bundlePath: "/tmp/Bridgey.app", codeValid: true),
            expected: expectedAdHoc
        ))
    }

    func testMutualAuthStoreRejectsUnknownExpiredAndReplayedNonces() throws {
        let store = ShareAuthStore(ttl: 60, maxSessions: 4)
        let session = try XCTUnwrap(ShareAuthSession.generate())
        let now = Date()
        store.register(session, now: now)

        let clientNonce = Data(repeating: 0x22, count: ShareAuthCrypto.nonceByteCount)
        let hello = ShareAuthHello(sessionID: session.id, clientNonce: ShareBase64URL.encode(clientNonce))

        let step = try XCTUnwrap(store.beginHandshake(hello: hello, now: now.addingTimeInterval(5)))
        let serverNonce = try XCTUnwrap(ShareBase64URL.decode(step.challenge.serverNonce))
        let hostProof = try XCTUnwrap(ShareBase64URL.decode(step.challenge.hostProof))
        XCTAssertTrue(ShareAuthCrypto.verifyHostProof(
            hostProof,
            secret: session.secret,
            sessionID: session.id,
            clientNonce: clientNonce,
            serverNonce: serverNonce
        ))

        let clientProof = ShareAuthCrypto.clientProof(
            secret: session.secret,
            sessionID: session.id,
            clientNonce: clientNonce,
            serverNonce: serverNonce
        )
        XCTAssertTrue(store.verifyConfirm(ShareAuthConfirm(clientProof: ShareBase64URL.encode(clientProof)), expectedClientProof: step.expectedClientProof))
        XCTAssertFalse(store.verifyConfirm(ShareAuthConfirm(clientProof: ShareBase64URL.encode(Data(repeating: 0, count: 32))), expectedClientProof: step.expectedClientProof))

        // Replaying the same client nonce is rejected.
        XCTAssertNil(store.beginHandshake(hello: hello, now: now.addingTimeInterval(6)))

        // Expired sessions are rejected.
        let freshNonce = Data(repeating: 0x33, count: ShareAuthCrypto.nonceByteCount)
        XCTAssertNil(store.beginHandshake(
            hello: ShareAuthHello(sessionID: session.id, clientNonce: ShareBase64URL.encode(freshNonce)),
            now: now.addingTimeInterval(61)
        ))
    }

    @MainActor
    func testLiveShareIPCServerRejectsUnauthorizedExternalProcess() async throws {
        let server = ShareIPCServer(
            port: 0,
            peerVerifier: LiveSharePeerVerifier(),
            statusProvider: { ShareStatusResponse(devices: [], selectedDeviceID: nil) },
            shareHandler: { _ in
                XCTFail("Unauthorized external process must not reach shareHandler")
                return ShareSubmitResponse(status: .rejected, message: "denied")
            }
        )
        let session = try XCTUnwrap(ShareAuthSession.generate())
        server.registerAuthSession(session)
        let port = try await startServer(server)
        defer { server.stop() }

        let clientNonce = try XCTUnwrap(ShareAuthCrypto.randomNonce())
        let helloPayload = try JSONEncoder().encode(ShareAuthHello(
            sessionID: session.id,
            clientNonce: ShareBase64URL.encode(clientNonce)
        ))
        let probeFrameHex = ShareIPCFrame(kind: .authHello, payload: helloPayload)
            .encode()
            .map { String(format: "%02x", $0) }
            .joined()
        let script = """
        import socket, sys
        s = socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=3)
        try:
            s.sendall(bytes.fromhex(sys.argv[2]))
            data = s.recv(4096)
            print(len(data))
        except (ConnectionResetError, BrokenPipeError):
            print(0)
        finally:
            s.close()
        """

        let byteCount: Int? = await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-c", script, String(port), probeFrameHex]
            let stdout = Pipe()
            process.standardOutput = stdout
            process.standardError = Pipe()
            do {
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { return nil }
                let output = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return output.flatMap(Int.init)
            } catch {
                return nil
            }
        }.value

        XCTAssertEqual(byteCount, 0)
    }

    @MainActor
    func testServerRejectsUnauthenticatedRequestsBeforeMutualAuth() async throws {
        let server = ShareIPCServer(
            port: 0,
            peerVerifier: StubPeerVerifier(allowed: true),
            statusProvider: { ShareStatusResponse(devices: [], selectedDeviceID: nil) },
            shareHandler: { _ in
                XCTFail("Unauthenticated connection must not reach shareHandler")
                return ShareSubmitResponse(status: .rejected, message: "denied")
            }
        )
        let port = try await startServer(server)
        defer { server.stop() }

        let statusReply = await Task.detached {
            Self.sendFrame(port: port, frame: ShareIPCFrame(kind: .statusRequest))
        }.value
        XCTAssertNil(statusReply)

        let submit = try JSONEncoder().encode(ShareSubmitRequest(
            targetDeviceID: nil,
            items: [ShareItemPayload(kind: .text, text: "spoofed")]
        ))
        let shareReply = await Task.detached {
            Self.sendFrame(port: port, frame: ShareIPCFrame(kind: .shareRequest, payload: submit))
        }.value
        XCTAssertNil(shareReply)
    }

    func testClientRejectsRogueHostOnStatusAndSubmissionWithoutSendingShareData() async throws {
        let session = try XCTUnwrap(ShareAuthSession.generate())
        let rogue = try RogueShareServer()
        defer { rogue.stop() }

        let statusResult = await Task.detached {
            ShareIPCConnectionClient.fetchStatusBlocking(port: rogue.port, session: session, timeoutSeconds: 3)
        }.value
        XCTAssertEqual(statusResult, .failure(.authenticationFailed))

        let uploadItem = ShareUploadItem(
            payload: ShareItemPayload(kind: .streamedFile, displayName: "secret.txt", size: 6),
            openReader: { ScriptedByteReader { Data("secret".utf8) } }
        )
        let submitResult = await Task.detached {
            ShareIPCConnectionClient.submitBlocking(
                port: rogue.port,
                session: session,
                items: [uploadItem],
                targetDeviceID: nil,
                timeoutSeconds: 3,
                progress: { _ in }
            )
        }.value
        XCTAssertEqual(submitResult, .failure(.authenticationFailed))

        // Rogue host must never receive statusRequest, shareRequest, or file chunk frames.
        XCTAssertEqual(rogue.receivedKinds, [.authHello, .authHello])
    }

    @MainActor
    func testAuthorizedMutualAuthStreamsOnlyUserSelectedBytesIntoStaging() async throws {
        var receivedFiles: [URL] = []
        var receivedBytes = Data()
        let session = try XCTUnwrap(ShareAuthSession.generate())
        let statusSnapshot = ShareStatusResponse(
            devices: [
                ShareDeviceSnapshot(
                    id: "11111111-1111-1111-1111-111111111111",
                    name: "Pixel",
                    connected: true,
                    selected: true,
                    filesAvailable: true,
                    foldersAvailable: false,
                    linksAvailable: true,
                    clipboardAvailable: true
                ),
            ],
            selectedDeviceID: "11111111-1111-1111-1111-111111111111"
        )
        let server = ShareIPCServer(
            port: 0,
            peerVerifier: StubPeerVerifier(allowed: true),
            statusProvider: { statusSnapshot },
            shareHandler: { request in
                receivedFiles = request.fileURLs
                if let first = request.fileURLs.first {
                    receivedBytes = (try? Data(contentsOf: first)) ?? Data()
                }
                request.cleanupTempFiles()
                return ShareSubmitResponse(status: .accepted, message: "ok")
            }
        )
        server.registerAuthSession(session)
        let port = try await startServer(server)
        defer { server.stop() }

        let statusResult = await Task.detached {
            ShareIPCConnectionClient.fetchStatusBlocking(port: port, session: session, timeoutSeconds: 3)
        }.value
        XCTAssertEqual(statusResult, .success(statusSnapshot))

        let payloadBytes = Data("user-selected-bytes".utf8)
        let sourceDir = FileManager.default.temporaryDirectory.appendingPathComponent("BridgeyShareTestSrc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sourceDir) }
        let sourceFile = sourceDir.appendingPathComponent("note.txt")
        try payloadBytes.write(to: sourceFile)

        let uploadItem = ShareUploadItem(
            payload: ShareItemPayload(kind: .streamedFile, displayName: "../../secret/note.txt", size: Int64(payloadBytes.count)),
            fileURL: sourceFile
        )
        let result = await Task.detached {
            ShareIPCConnectionClient.submitBlocking(
                port: port,
                session: session,
                items: [uploadItem],
                targetDeviceID: nil,
                timeoutSeconds: 3,
                progress: { _ in }
            )
        }.value

        XCTAssertEqual(result, .success(ShareSubmitResponse(status: .accepted, message: "ok")))
        XCTAssertEqual(receivedFiles.count, 1)
        XCTAssertEqual(receivedFiles.first?.lastPathComponent, "note.txt")
        XCTAssertEqual(receivedBytes, payloadBytes)
        XCTAssertFalse(receivedFiles.first.map { FileManager.default.fileExists(atPath: $0.path) } ?? true)
    }

    @MainActor
    func testShortReadAndReadErrorAbortUploadAndDiscardStaging() async throws {
        var handlerCalled = false
        let session = try XCTUnwrap(ShareAuthSession.generate())
        let server = ShareIPCServer(
            port: 0,
            peerVerifier: StubPeerVerifier(allowed: true),
            statusProvider: { ShareStatusResponse(devices: [], selectedDeviceID: nil) },
            shareHandler: { request in
                handlerCalled = true
                request.cleanupTempFiles()
                return ShareSubmitResponse(status: .accepted, message: "unexpected")
            }
        )
        server.registerAuthSession(session)
        let port = try await startServer(server)
        defer { server.stop() }

        let stagingBefore = Self.stagingEntries()

        // 1) Read error mid-stream must propagate and never send uploadFinish.
        let readCounter = LockedBox(0)
        let failingItem = ShareUploadItem(
            payload: ShareItemPayload(kind: .streamedFile, displayName: "ioerr.bin", size: 64),
            openReader: {
                ScriptedByteReader {
                    let count = readCounter.withLock { value -> Int in
                        value += 1
                        return value
                    }
                    if count == 1 { return Data(repeating: 0x41, count: 16) }
                    throw POSIXError(.EIO)
                }
            }
        )
        let errorResult = await Task.detached {
            ShareIPCConnectionClient.submitBlocking(
                port: port,
                session: session,
                items: [failingItem],
                targetDeviceID: nil,
                timeoutSeconds: 3,
                progress: { _ in }
            )
        }.value
        XCTAssertEqual(errorResult, .failure(.readFailed))

        // 2) Short read (EOF before declared size) must abort on client side.
        let shortCounter = LockedBox(0)
        let shortItem = ShareUploadItem(
            payload: ShareItemPayload(kind: .streamedFile, displayName: "short.bin", size: 100),
            openReader: {
                ScriptedByteReader {
                    let count = shortCounter.withLock { value -> Int in
                        value += 1
                        return value
                    }
                    return count == 1 ? Data(repeating: 0x42, count: 10) : nil
                }
            }
        )
        let shortResult = await Task.detached {
            ShareIPCConnectionClient.submitBlocking(
                port: port,
                session: session,
                items: [shortItem],
                targetDeviceID: nil,
                timeoutSeconds: 3,
                progress: { _ in }
            )
        }.value
        XCTAssertEqual(shortResult, .failure(.readFailed))

        // 3) Server-side byte count check rejects uploadFinish when fewer bytes were uploaded than declared.
        let serverReject = await Task.detached {
            Self.sendIncompleteWireUpload(port: port, session: session, declaredSize: 100, sentBytes: Data(repeating: 0x43, count: 10))
        }.value
        XCTAssertEqual(serverReject?.status, .rejected)

        await Self.waitUntilStagingMatches(stagingBefore)
        XCTAssertFalse(handlerCalled)
        XCTAssertEqual(Self.stagingEntries(), stagingBefore)
    }

    @MainActor
    func testCancelledUploadAbortsInFlightAndDiscardsStaging() async throws {
        var handlerCalled = false
        let session = try XCTUnwrap(ShareAuthSession.generate())
        let server = ShareIPCServer(
            port: 0,
            peerVerifier: StubPeerVerifier(allowed: true),
            statusProvider: { ShareStatusResponse(devices: [], selectedDeviceID: nil) },
            shareHandler: { request in
                handlerCalled = true
                request.cleanupTempFiles()
                return ShareSubmitResponse(status: .accepted, message: "unexpected")
            }
        )
        server.registerAuthSession(session)
        let port = try await startServer(server)
        defer { server.stop() }

        let stagingBefore = Self.stagingEntries()
        let firstChunkSent = DispatchSemaphore(value: 0)
        let allowSecondRead = DispatchSemaphore(value: 0)
        let readStep = LockedBox(0)
        let cancellation = ShareUploadCancellation()

        let uploadItem = ShareUploadItem(
            payload: ShareItemPayload(kind: .streamedFile, displayName: "cancel.bin", size: 2048),
            openReader: {
                ScriptedByteReader {
                    let step = readStep.withLock { value -> Int in
                        value += 1
                        return value
                    }
                    if step == 1 {
                        return Data(repeating: 0x55, count: 512)
                    }
                    firstChunkSent.signal()
                    _ = allowSecondRead.wait(timeout: .now() + 3)
                    return Data(repeating: 0x55, count: 512)
                }
            }
        )

        let submitTask = Task.detached {
            ShareIPCConnectionClient.submitBlocking(
                port: port,
                session: session,
                items: [uploadItem],
                targetDeviceID: nil,
                timeoutSeconds: 5,
                cancellation: cancellation,
                progress: { _ in }
            )
        }

        await Task.detached {
            _ = Self.waitSemaphore(firstChunkSent, seconds: 3)
        }.value
        cancellation.cancel()
        allowSecondRead.signal()

        let result = await submitTask.value
        XCTAssertEqual(result, .failure(.cancelled))

        await Self.waitUntilStagingMatches(stagingBefore)
        XCTAssertFalse(handlerCalled)
        XCTAssertEqual(Self.stagingEntries(), stagingBefore)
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

    func testLegacyPeerFileTransfersStartWithoutFeatureUpdateAndKeepDeviceCheck() {
        let legacyA = "11111111-1111-1111-1111-111111111111"
        let deviceB = "22222222-2222-2222-2222-222222222222"
        var queue = FileSendQueue<OutgoingQueuedFile>()
        let fileA1 = OutgoingQueuedFile(url: URL(fileURLWithPath: "/tmp/picker.pdf"), deviceID: legacyA)
        let fileA2 = OutgoingQueuedFile(url: URL(fileURLWithPath: "/tmp/drop.png"), deviceID: legacyA)
        let fileB1 = OutgoingQueuedFile(url: URL(fileURLWithPath: "/tmp/other.txt"), deviceID: deviceB)
        queue.enqueue(id: "a1", item: fileA1)
        queue.enqueue(id: "a2", item: fileA2)
        queue.enqueue(id: "b1", item: fileB1)

        // Legacy peer predating features.update treats .files as enabled.
        let legacyFilesAvailable = effectiveFeatureAvailable(
            localEnabled: true,
            remoteEnabled: featureEnabledByLegacyPeer(.files)
        )
        XCTAssertTrue(legacyFilesAvailable)

        // Connected to legacy peer A without remoteFeatureStateReceived: picker file starts immediately.
        XCTAssertEqual(
            nextOutgoingFileAction(queue: &queue, connectedDeviceID: legacyA, filesAvailable: legacyFilesAvailable),
            .start(id: "a1", item: fileA1)
        )
        XCTAssertTrue(queue.finish(id: "a1"))

        // Reconnect to device B: only B's queued file starts; legacy A's drop file remains queued.
        XCTAssertEqual(
            nextOutgoingFileAction(queue: &queue, connectedDeviceID: deviceB, filesAvailable: true),
            .start(id: "b1", item: fileB1)
        )
        XCTAssertTrue(queue.finish(id: "b1"))
        XCTAssertEqual(
            nextOutgoingFileAction(queue: &queue, connectedDeviceID: deviceB, filesAvailable: true),
            .wait
        )

        // Reconnect back to legacy peer A: queued file for A starts without waiting for features.update.
        XCTAssertEqual(
            nextOutgoingFileAction(queue: &queue, connectedDeviceID: legacyA, filesAvailable: legacyFilesAvailable),
            .start(id: "a2", item: fileA2)
        )
        XCTAssertTrue(queue.finish(id: "a2"))

        // Pending shares with files/text dispatch immediately on legacy peers; web URLs wait briefly for features.update.
        XCTAssertTrue(pendingShareCanDispatch(containsWebURL: false, isConnected: true, featureStateReceived: false, legacyLinkFallbackReady: false))
        XCTAssertFalse(pendingShareCanDispatch(containsWebURL: true, isConnected: true, featureStateReceived: false, legacyLinkFallbackReady: false))
        XCTAssertTrue(pendingShareCanDispatch(containsWebURL: true, isConnected: true, featureStateReceived: false, legacyLinkFallbackReady: true))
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

    private static func waitSemaphore(_ semaphore: DispatchSemaphore, seconds: TimeInterval) -> DispatchTimeoutResult {
        semaphore.wait(timeout: .now() + seconds)
    }

    @MainActor
    private static func waitUntilStagingMatches(_ expected: Set<String>) async {
        for _ in 0..<50 {
            if stagingEntries().isSubset(of: expected) { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    private static func stagingEntries() -> Set<String> {
        let items = (try? FileManager.default.contentsOfDirectory(atPath: shareIncomingStagingRoot.path)) ?? []
        return Set(items)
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

    private static func sendIncompleteWireUpload(
        port: UInt16,
        session: ShareAuthSession,
        declaredSize: Int64,
        sentBytes: Data
    ) -> ShareSubmitResponse? {
        guard let fd = connect(port: port) else { return nil }
        defer { Darwin.close(fd) }
        var buffer = ShareIPCFrameBuffer()

        guard let clientNonce = ShareAuthCrypto.randomBytes(count: ShareAuthCrypto.nonceByteCount),
              let helloData = try? JSONEncoder().encode(ShareAuthHello(
                  sessionID: session.id,
                  clientNonce: ShareBase64URL.encode(clientNonce)
              )),
              sendAll(fd: fd, data: ShareIPCFrame(kind: .authHello, payload: helloData).encode()),
              let challengeFrame = readFrame(fd: fd, buffer: &buffer),
              challengeFrame.kind == .authChallenge,
              let challenge = try? JSONDecoder().decode(ShareAuthChallenge.self, from: challengeFrame.payload),
              let serverNonce = ShareBase64URL.decode(challenge.serverNonce) else {
            return nil
        }

        let clientProof = ShareAuthCrypto.clientProof(
            secret: session.secret,
            sessionID: session.id,
            clientNonce: clientNonce,
            serverNonce: serverNonce
        )
        guard let confirmData = try? JSONEncoder().encode(ShareAuthConfirm(clientProof: ShareBase64URL.encode(clientProof))),
              sendAll(fd: fd, data: ShareIPCFrame(kind: .authConfirm, payload: confirmData).encode()),
              let requestData = try? JSONEncoder().encode(ShareSubmitRequest(
                  targetDeviceID: nil,
                  items: [ShareItemPayload(kind: .streamedFile, displayName: "short-wire.bin", size: declaredSize)]
              )),
              sendAll(fd: fd, data: ShareIPCFrame(kind: .shareRequest, payload: requestData).encode()),
              let needFrame = readFrame(fd: fd, buffer: &buffer),
              let need = try? JSONDecoder().decode(ShareSubmitResponse.self, from: needFrame.payload),
              need.status == .needUpload,
              let token = need.uploadToken,
              sendAll(fd: fd, data: ShareIPCFrame(kind: .uploadChunk, payload: encodeUploadChunk(itemIndex: 0, data: sentBytes)).encode()),
              let finishData = try? JSONEncoder().encode(ShareUploadFinishRequest(uploadToken: token)),
              sendAll(fd: fd, data: ShareIPCFrame(kind: .uploadFinish, payload: finishData).encode()),
              let finalFrame = readFrame(fd: fd, buffer: &buffer) else {
            return nil
        }
        return try? JSONDecoder().decode(ShareSubmitResponse.self, from: finalFrame.payload)
    }
}

private final class RogueShareServer: @unchecked Sendable {
    let port: UInt16
    private let listenFD: Int32
    private let kindsBox = LockedBox<[ShareIPCFrameKind]>([])
    private let stoppedBox = LockedBox(false)

    var receivedKinds: [ShareIPCFrameKind] {
        kindsBox.withLock { $0 }
    }

    init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 8) == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EIO)
        }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &len)
            }
        }
        guard named == 0 else {
            Darwin.close(fd)
            throw POSIXError(.EIO)
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)

        DispatchQueue.global().async { [weak self] in
            self?.serveLoop()
        }
    }

    func stop() {
        stoppedBox.withLock { $0 = true }
        _ = Darwin.shutdown(listenFD, SHUT_RDWR)
        Darwin.close(listenFD)
    }

    private func serveLoop() {
        while !stoppedBox.withLock({ $0 }) {
            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 { break }
            handleClient(fd: clientFD)
        }
    }

    private func handleClient(fd: Int32) {
        defer { Darwin.close(fd) }
        var buffer = ShareIPCFrameBuffer()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.recv(fd, &chunk, chunk.count, 0)
            if count <= 0 { break }
            buffer.append(Data(chunk[0..<count]))
            while let frame = try? buffer.nextFrame() {
                kindsBox.withLock { $0.append(frame.kind) }
                if frame.kind == .authHello {
                    let bogus = ShareAuthChallenge(
                        serverNonce: ShareBase64URL.encode(Data(repeating: 0xAA, count: 32)),
                        hostProof: ShareBase64URL.encode(Data(repeating: 0x00, count: 32))
                    )
                    if let payload = try? JSONEncoder().encode(bogus) {
                        let data = ShareIPCFrame(kind: .authChallenge, payload: payload).encode()
                        data.withUnsafeBytes { raw in
                            guard let base = raw.baseAddress else { return }
                            _ = Darwin.send(fd, base, data.count, 0)
                        }
                    }
                }
            }
        }
    }
}
