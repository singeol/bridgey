import AppKit
import SwiftUI
import XCTest
@testable import BridgeyMac

final class MenuBarPanelLayoutTests: XCTestCase {
    @MainActor func testHeightChangeKeepsTheTopEdgeAndWindowInsets() throws {
        let frame = CGRect(x: -520, y: 313, width: 340, height: 465)
        let compact = try XCTUnwrap(MenuBarWindowAnchor.correctedFrame(
            frame: frame, layoutHeight: 455, cardHeight: 214.5, menuBottom: 782, visibleBottom: 0
        ))
        XCTAssertEqual(compact, CGRect(x: -520, y: 553, width: 340, height: 225))
        XCTAssertNil(MenuBarWindowAnchor.correctedFrame(
            frame: compact, layoutHeight: 215, cardHeight: 214.5, menuBottom: 782, visibleBottom: 0
        ))
        XCTAssertEqual(MenuBarWindowAnchor.correctedFrame(
            frame: compact, layoutHeight: 215, cardHeight: 455, menuBottom: 782, visibleBottom: 0
        ), frame)
    }

    @MainActor func testStaleHeightAndPositionAreRepairedTogetherOnSmallDisplay() {
        let stale = CGRect(x: 70, y: -400, width: 340, height: 215)
        XCTAssertEqual(MenuBarWindowAnchor.correctedFrame(
            frame: stale, layoutHeight: 215, cardHeight: 600, menuBottom: -100, visibleBottom: -600
        ), CGRect(x: 70, y: -600, width: 340, height: 500))
        XCTAssertNil(MenuBarWindowAnchor.correctedFrame(
            frame: stale, layoutHeight: 215, cardHeight: 0, menuBottom: -181, visibleBottom: -600
        ))
    }

    @MainActor func testPhoneLossShrinksTheVisibleCardInsideAReusedWindow() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("Window positioning requires a screen") }
        let top = min(screen.visibleFrame.maxY,
                      screen.frame.maxY - max(screen.safeAreaInsets.top, NSStatusBar.system.thickness))
        let tall = NSRect(x: screen.visibleFrame.midX - 170, y: top - 459, width: 340, height: 455)
        let window = NSPanel(contentRect: tall, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.animationBehavior = .none
        defer { window.orderOut(nil); window.close() }

        var presentations = 0
        func card(_ height: CGFloat) -> some View {
            fixture(height: height - 32, transfers: 0)
                .background(MenuBarWindowAnchor(onShow: { presentations += 1 }))
        }
        let host = NSHostingController(rootView: card(tall.height))
        // Model MenuBarExtra retaining the connected window while SwiftUI
        // replaces the phone with the shorter connection-check card.
        host.sizingOptions = []
        window.contentViewController = host
        window.setFrame(tall, display: false)
        window.orderFrontRegardless()
        try await Task.sleep(nanoseconds: 100_000_000)
        for height: CGFloat in [215, 254, 455, 215, 182] {
            // AppKit sometimes restores its saved frame before the pending
            // SwiftUI layout pass, even when the panel has stayed open.
            if height == 182 { window.setFrame(tall, display: false) }
            host.rootView = card(height)
            try await Task.sleep(nanoseconds: 100_000_000)
            let marker = try XCTUnwrap(anchor(in: host.view))
            let rect = window.convertToScreen(marker.convert(marker.bounds, to: nil))
            XCTAssertEqual(rect.maxY, top - 4, accuracy: 1)
            XCTAssertEqual(rect.minX, tall.minX, accuracy: 1)
            XCTAssertEqual(rect.height, height, accuracy: 1)
            XCTAssertEqual(window.frame.height, height, accuracy: 1)
            XCTAssertEqual(presentations, 1)
        }
    }

    @MainActor private func anchor(in view: NSView) -> MenuBarWindowAnchor.AnchorView? {
        if let match = view as? MenuBarWindowAnchor.AnchorView { return match }
        for child in view.subviews {
            if let match = anchor(in: child) { return match }
        }
        return nil
    }

    @MainActor func testFirstOpenAfterTallPanelPreservesSystemHorizontalPlacement() throws {
        let frame = CGRect(x: 1050, y: 440, width: 340, height: 182)
        let top = try XCTUnwrap(MenuBarWindowAnchor.correctedTopLeft(
            frame: frame, menuBottom: 772, visibleBottom: 0
        ))
        XCTAssertEqual(top, CGPoint(x: 1050, y: 768))
        var corrected = frame
        corrected.origin.y = top.y - frame.height
        XCTAssertNil(MenuBarWindowAnchor.correctedTopLeft(
            frame: corrected, menuBottom: 772, visibleBottom: 0
        ))
    }

    @MainActor func testPlacementUsesCurrentScreenCoordinatesAndPreservesNativeMargins() {
        var frame = CGRect(x: -600, y: -640, width: 340, height: 182)
        XCTAssertEqual(MenuBarWindowAnchor.correctedTopLeft(
            frame: frame, menuBottom: -280, visibleBottom: -960
        ), CGPoint(x: -600, y: -284))
        frame.origin.y = -470
        XCTAssertNil(MenuBarWindowAnchor.correctedTopLeft(
            frame: frame, menuBottom: -280, visibleBottom: -960
        ))
        frame.size.height = 678
        XCTAssertEqual(MenuBarWindowAnchor.correctedTopLeft(
            frame: frame, menuBottom: -280, visibleBottom: -960
        ), CGPoint(x: -600, y: -282))
    }

    @MainActor func testReopeningSamePanelWithoutAResizeRepairsStaleOrigin() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("Window positioning requires a screen") }
        let top = min(screen.visibleFrame.maxY,
                      screen.frame.maxY - max(screen.safeAreaInsets.top, NSStatusBar.system.thickness))
        let stale = NSRect(x: screen.visibleFrame.midX - 170, y: top - 330, width: 340, height: 182)
        let window = NSPanel(contentRect: stale, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.animationBehavior = .none
        defer { window.orderOut(nil); window.close() }
        let anchor = MenuBarWindowAnchor.AnchorView(frame: NSRect(origin: .zero, size: stale.size))
        var presentations = 0
        anchor.onShow = { presentations += 1 }
        window.contentView = anchor
        for count in 1...3 {
            window.setFrame(stale, display: false)
            // Let any pending resize notifications drain while the panel is hidden.
            try await Task.sleep(nanoseconds: 50_000_000)
            window.orderFrontRegardless()
            try await Task.sleep(nanoseconds: 100_000_000)
            XCTAssertEqual(presentations, count)
            XCTAssertEqual(window.frame.maxY, top - 4, accuracy: 1)
            XCTAssertEqual(window.frame.minX, stale.minX, accuracy: 1)
            XCTAssertEqual(window.frame.height, stale.height, accuracy: 1)
            window.orderOut(nil)
        }
    }

    @MainActor func testCompactPanelRejectsStaleTallWindowProposal() {
        let host = NSHostingController(rootView: fixture(height: 120, transfers: 10))
        let natural = host.sizeThatFits(in: NSSize(width: 340, height: 400))
        let stale = host.sizeThatFits(in: NSSize(width: 340, height: 1800))
        XCTAssertEqual(natural.width, 340, accuracy: 0.5)
        XCTAssertLessThan(natural.height, 250)
        XCTAssertEqual(stale.height, natural.height, accuracy: 0.5)
    }

    @MainActor func testPanelShrinksAfterRepeatedConnectionStateChanges() {
        let host = NSHostingController(rootView: fixture(height: 120, transfers: 10))
        let proposal = NSSize(width: 340, height: 1800)
        let compact = host.sizeThatFits(in: proposal)
        for _ in 0..<5 {
            host.rootView = fixture(height: 480, transfers: 10)
            let expanded = host.sizeThatFits(in: proposal)
            XCTAssertGreaterThan(expanded.height, compact.height + 300)
            host.rootView = fixture(height: 120, transfers: 10)
            XCTAssertEqual(host.sizeThatFits(in: proposal).height, compact.height, accuracy: 0.5)
        }
    }

    @MainActor func testTransferHistoryRowDoesNotExpandVertically() {
        let host = NSHostingController(rootView: fixture(height: 120, transfers: 0))
        let proposal = NSSize(width: 340, height: 1800)
        let withoutHistory = host.sizeThatFits(in: proposal)
        host.rootView = fixture(height: 120, transfers: 10)
        let withHistory = host.sizeThatFits(in: proposal)
        XCTAssertGreaterThan(withHistory.height, withoutHistory.height)
        XCTAssertLessThan(withHistory.height - withoutHistory.height, 60)
        host.rootView = fixture(height: 120, transfers: 0)
        XCTAssertEqual(host.sizeThatFits(in: proposal).height, withoutHistory.height, accuracy: 0.5)
    }

    @MainActor private func fixture(height: CGFloat, transfers: Int) -> some View {
        MenuBarPanelSurface {
            VStack(alignment: .leading, spacing: 14) {
                Color.clear.frame(height: height)
                if transfers > 0 { FileTransfersSummaryButton(count: transfers, action: {}) }
            }
            .padding(16)
        }
    }
}
