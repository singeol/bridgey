import Foundation
import XCTest
@testable import BridgeyMac

final class ScreenSourceTests: XCTestCase {
    func testChoosingRequiresAnExplicitVisibleTarget() {
        let a = ShareSource(id: .display(1), label: "Display")
        let b = ShareSource(id: .display(2), label: "Display")
        let w = ShareSource(id: .window(2, 123), label: "Document")
        let sources = [a, b, w]
        XCTAssertTrue(ShareSource.permits(b.id, in: sources))
        XCTAssertFalse(ShareSource.permits(nil, in: sources))
        XCTAssertTrue(ShareSource.permits(w.id, in: sources))
        XCTAssertFalse(ShareSource.permits(w.id, in: [a, b]))
        XCTAssertFalse(ShareSource.permits(.window(2, 124), in: sources))
    }

    func testChangingSourcesKeepsTheDecoderCanvasUntilTheSessionEnds() throws {
        var canvas = ShareCanvas()
        XCTAssertNil(canvas.size(for: .zero, edge: 960))
        let first = try XCTUnwrap(canvas.size(for: CGSize(width: 1920, height: 1080), edge: 960))
        let second = try XCTUnwrap(canvas.size(for: CGSize(width: 800, height: 1600), edge: 960))
        XCTAssertEqual(first.width, second.width)
        XCTAssertEqual(first.height, second.height)
        XCTAssertNil(canvas.size(for: .zero, edge: 960))
        canvas = ShareCanvas()
        let next = try XCTUnwrap(canvas.size(for: CGSize(width: 800, height: 1600), edge: 960))
        XCTAssertEqual(next.width, 480)
        XCTAssertEqual(next.height, 960)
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
