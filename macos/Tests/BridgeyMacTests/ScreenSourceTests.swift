import Foundation
import XCTest
@testable import BridgeyMac

final class ScreenSourceTests: XCTestCase {
    func testDisplayChoiceAndSwitchingToWindowRequiresExplicitSelection() {
        let a = ShareSource(id: .display(1), label: "Display")
        let b = ShareSource(id: .display(2), label: "Display")
        let w = ShareSource(id: .window(2, 123), label: "Document")
        let sources = [a, b, w]
        XCTAssertEqual(ShareSource.defaultDisplay(in: sources, main: 2), b.id)
        XCTAssertEqual(ShareSource.defaultDisplay(in: sources, main: 3), a.id)
        XCTAssertNil(ShareSource.defaultDisplay(in: [w], main: 1))
        XCTAssertTrue(ShareSource.permits(b.id, window: false, in: sources))
        XCTAssertFalse(ShareSource.permits(b.id, window: true, in: sources))
        XCTAssertFalse(ShareSource.permits(nil, window: true, in: sources))
        XCTAssertTrue(ShareSource.permits(w.id, window: true, in: sources))
        XCTAssertFalse(ShareSource.permits(w.id, window: false, in: sources))
        XCTAssertFalse(ShareSource.permits(w.id, window: true, in: [a, b]))
        XCTAssertFalse(ShareSource.permits(.window(2, 124), window: true, in: sources))
    }

    func testOnlyVisibleOtherApplicationsNormalWindowsAreListed() {
        let pid = ProcessInfo.processInfo.processIdentifier
        XCTAssertNil(ShareTarget.windowID(5, owner: pid, layer: 0, visible: true))
        XCTAssertNil(ShareTarget.windowID(5, owner: pid + 1, layer: 0, visible: false))
        XCTAssertNil(ShareTarget.windowID(5, owner: pid + 1, layer: 2, visible: true))
        XCTAssertEqual(ShareTarget.windowID(5, owner: pid + 1, layer: 0, visible: true), .window(5, pid + 1))
    }

    func testWindowCapturePreservesBoundsAndEvenDimensions() throws {
        for edge in [800, 960, 1600] {
            let frame = try XCTUnwrap(ShareTarget.captureSize(CGSize(width: 1080, height: 1920), edge: edge))
            XCTAssertEqual(frame.height, edge)
            XCTAssertEqual(frame.width, edge * 9 / 16)
        }
        let small = try XCTUnwrap(ShareTarget.captureSize(CGSize(width: 371, height: 219), edge: 960))
        XCTAssertEqual(small.width, 370)
        XCTAssertEqual(small.height, 218)
        XCTAssertNil(ShareTarget.captureSize(.zero, edge: 960))
        XCTAssertNil(ShareTarget.captureSize(CGSize(width: CGFloat.infinity, height: 300), edge: 800))
    }
}
