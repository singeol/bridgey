import Foundation
import XCTest
@testable import BridgeyMac

final class ScreenSourceTests: XCTestCase {
    func testTabsSeparateWindowsFromDisplaysAndIgnoreSearchOnDisplays() {
        let options = [ShareSource(id: .display(9), label: "Monitor"),
                       ShareSource(id: .window(2, 1), label: "Editor — Notes"),
                       ShareSource(id: .window(3, 1), label: "Browser")]
        XCTAssertEqual(ShareSource.filtered(options, displays: true, query: "editor").map(\.id), [.display(9)])
        XCTAssertEqual(ShareSource.filtered(options, displays: false, query: " NOTES ").map(\.id), [.window(2, 1)])
        XCTAssertEqual(ShareSource.filtered(options, displays: false, query: "").count, 2)
    }

    func testWindowFitsVisibleScreenIncludingSecondaryMonitorAndDock() {
        for visible in [CGRect(x: -1720, y: 76, width: 1720, height: 607),
                        CGRect(x: 0, y: 90, width: 1512, height: 855),
                        CGRect(x: 104, y: -640, width: 704, height: 455)] {
            let frame = ScreenLayout.frame(CGSize(width: 710, height: 5000), in: visible)
            XCTAssertTrue(visible.contains(frame))
            XCTAssertGreaterThanOrEqual(frame.minY, visible.minY + 15)
            XCTAssertLessThanOrEqual(frame.maxY, visible.maxY - 15)
        }
    }

    func testResizeMapsThePhoneImageAndRejectsLetterboxInput() {
        let rect = ScreenLayout.image(CGSize(width: 450, height: 900), in: CGSize(width: 800, height: 600))
        XCTAssertEqual(rect, CGRect(x: 250, y: 0, width: 300, height: 600))
        let center = CGPoint(x: 400, y: 300)
        XCTAssertEqual(ScreenLayout.gesture(from: center, to: center, in: rect, seconds: 0.1), "5000,5000,5000,5000,50")
        XCTAssertEqual(ScreenLayout.gesture(from: center, to: CGPoint(x: 325, y: 150), in: rect, seconds: 0.25),
                       "5000,5000,2500,2500,250")
        XCTAssertNil(ScreenLayout.gesture(from: .zero, to: center, in: rect, seconds: 0.5))
        XCTAssertNil(ScreenLayout.gesture(from: center, to: .zero, in: rect, seconds: 0.5))
        XCTAssertNil(ScreenLayout.gesture(from: center, to: center, in: rect, seconds: 3))
    }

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
