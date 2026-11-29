import XCTest
@testable import BridgeyMac
import BridgeyShareCore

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
        buffer.append(ShareIPCFrame(kind: .statusRequest).encode() + ShareIPCFrame(kind: .uploadFinish, payload: Data([1])).encode())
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

    func testPathClassification() {
        XCTAssertTrue(SharePathClassifier.shouldStreamFile(at: URL(fileURLWithPath: "/private/var/folders/ab/cd/T/x.png")))
        XCTAssertTrue(SharePathClassifier.shouldStreamFile(at: URL(fileURLWithPath: "/Users/me/Library/Containers/app/Data/x")))
        XCTAssertFalse(SharePathClassifier.shouldStreamFile(at: URL(fileURLWithPath: "/Users/me/Documents/x.pdf")))
    }

    func testFileNameSanitizing() {
        XCTAssertEqual(SharePathClassifier.sanitizeFileName("../../etc/passwd"), "passwd")
        XCTAssertEqual(SharePathClassifier.sanitizeFileName(""), "SharedFile")
        XCTAssertEqual(SharePathClassifier.sanitizeFileName("..."), "SharedFile")
        XCTAssertEqual(SharePathClassifier.sanitizeFileName("a\u{01}b:c.txt"), "abc.txt")
        let long = String(repeating: "a", count: 400) + ".png"
        let result = SharePathClassifier.sanitizeFileName(long)
        XCTAssertLessThanOrEqual(result.utf8.count, 200)
        XCTAssertTrue(result.hasSuffix(".png"))
    }

    func testWebURLValidation() {
        XCTAssertEqual(SharePathClassifier.validatedWebURL(" https://example.com/a?b=1 "), "https://example.com/a?b=1")
        XCTAssertNil(SharePathClassifier.validatedWebURL("file:///etc/passwd"))
        XCTAssertNil(SharePathClassifier.validatedWebURL("https://u:p@example.com"))
        XCTAssertNil(SharePathClassifier.validatedWebURL("https://exa mple.com"))
        XCTAssertNil(SharePathClassifier.validatedWebURL("javascript:alert(1)"))
    }

    func testPendingShareMatching() {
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
    }

    func testPendingShareExpiryAndTrim() {
        let now = Date()
        let queue = [
            PendingShareEntry(targetDeviceID: nil, payload: 1, createdAt: now.addingTimeInterval(-pendingShareTTL - 1)),
            PendingShareEntry(targetDeviceID: nil, payload: 2, createdAt: now),
        ]
        let parts = partitionExpiredPendingShares(queue: queue, now: now)
        XCTAssertEqual(parts.expired.map(\.payload), [1])
        XCTAssertEqual(parts.active.map(\.payload), [2])
        let trimmed = trimPendingShares(queue: queue, maxSize: 1)
        XCTAssertEqual(trimmed.kept.map(\.payload), [2])
        XCTAssertEqual(trimmed.evicted.map(\.payload), [1])
    }
}
