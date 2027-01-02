import Foundation
import XCTest
@testable import BridgeyMac

final class ScreenVideoTests: XCTestCase {
    func testViewerPauseRequiresAnOrderedPairForEachSurface() {
        var viewer = ViewerPause()
        XCTAssertFalse(viewer.resume(1))
        XCTAssertFalse(viewer.pause(2))
        XCTAssertTrue(viewer.pause(1))
        XCTAssertFalse(viewer.pause(1))
        XCTAssertFalse(viewer.resume(2))
        XCTAssertTrue(viewer.paused)
        XCTAssertTrue(viewer.resume(1))
        XCTAssertFalse(viewer.paused)
        XCTAssertFalse(viewer.resume(1))
        XCTAssertTrue(viewer.pause(2))
        XCTAssertFalse(viewer.resume(1))
        XCTAssertTrue(viewer.paused)
        XCTAssertTrue(viewer.resume(2))
        viewer = ViewerPause()
        XCTAssertFalse(viewer.resume(2))
    }

    func testMigrationCanOnlyShrink() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        let old = MacTrustedDevice(id: "old", name: "Old", identityKey: "pin")
        let new = MacTrustedDevice(id: "new", name: "New", identityKey: "pin2")
        let m = Migration07(defaults: defaults)
        m.seed([old], now: start)
        m.seed([old, new], now: start)
        XCTAssertFalse(m.permits("new", "pin2", now: start))
        XCTAssertFalse(m.permits("old", "changed", now: start))
        XCTAssertFalse(m.permits("old", nil, now: start))
        XCTAssertTrue(m.permits("old", "pin", now: start))
        XCTAssertFalse(m.permits("old", "pin", now: start.addingTimeInterval(-1)))
        XCTAssertFalse(m.permits("old", "pin", now: start.addingTimeInterval(30 * 86400)))
        m.retire("old")
        let next = Migration07(defaults: defaults)
        next.seed([old], now: start)
        XCTAssertFalse(next.permits("old", "pin", now: start))
    }

    func testWindowRequiresKeyAfterCongestionAndRecovers() {
        var w = VideoWindow(.speed)
        XCTAssertFalse(w.admit(0, key: false, now: 0))
        for i in 0..<4 { XCTAssertTrue(w.admit(Int64(i), key: i == 0, now: 0)) }
        XCTAssertFalse(w.admit(4, key: false, now: 150))
        let reduced = w.bitrate
        XCTAssertLessThan(reduced, VideoPreset.speed.ceiling)
        for i in 0..<4 { w.ack(Int64(i), now: 180) }
        XCTAssertFalse(w.admit(4, key: false, now: 200))
        for i in 0..<30 {
            let time = Int64(500 + i * 33)
            XCTAssertTrue(w.admit(Int64(i + 4), key: i == 0, now: time))
            w.ack(Int64(i + 4), now: time + 25)
        }
        XCTAssertGreaterThan(w.bitrate, reduced)
        XCTAssertLessThanOrEqual(w.bitrate, VideoPreset.speed.ceiling)
    }

    func testFragmentBoundariesAndOrder() throws {
        let bytes = Data(repeating: 42, count: VideoUnit.limit)
        let parts = try VideoUnit(width: 960, height: 540, bytes: bytes).parts()
        var buffer = VideoUnit.Assembly()
        XCTAssertThrowsError(try buffer.append(parts[1]))
        XCTAssertThrowsError(try buffer.append(Data(parts[0].prefix(10))))
        XCTAssertThrowsError(try VideoUnit(width: 1602, height: 500, bytes: bytes).parts())
        XCTAssertThrowsError(try VideoUnit(width: 960, height: 540, bytes: bytes + Data([1])).parts())
        let result = try parts.compactMap { try buffer.append($0) }
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.bytes, bytes)
    }

    func testAnnexBWithBothStartCodeLengths() throws {
        let bytes = Data([0,0,0,1,64,1, 0,0,1,66,1, 0,0,0,1,68,1, 0,0,0,1,38,1])
        let parsed = try HEVC.unpack(bytes)
        XCTAssertTrue(parsed.key)
        XCTAssertEqual(parsed.sets, [Data([64,1]), Data([66,1]), Data([68,1])])
        XCTAssertEqual(parsed.frame, Data([0,0,0,2,38,1]))
        XCTAssertThrowsError(try HEVC.unpack(Data([0,0,1,64,1])))
        XCTAssertThrowsError(try HEVC.unpack(Data([0,0,1,38])))
    }
}
