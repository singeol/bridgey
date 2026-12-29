import AppKit
import SwiftUI

// MenuBarExtra positions the panel horizontally under its status item. After
// a tall panel closes, the next, shorter panel can inherit its bottom edge.
// Only correct the vertical position of this specific menu-bar window.
struct MenuBarWindowAnchor: NSViewRepresentable {
    let onShow: () -> Void

    func makeNSView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.onShow = onShow
        return view
    }

    func updateNSView(_ view: AnchorView, context: Context) {
        view.schedulePlacement()
    }

    final class AnchorView: NSView {
        var onShow: (() -> Void)?
        private var pendingPlacement = false
        private var visibility: NSKeyValueObservation?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            visibility = nil
            if let window {
                NotificationCenter.default.removeObserver(self, name: nil, object: window)
            }
            super.viewWillMove(toWindow: newWindow)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            // A reused, non-key panel can reopen without resizing or changing
            // its occlusion state. Observe the actual presentation as well.
            visibility = window.observe(\.isVisible, options: [.initial, .old, .new]) { [weak self] _, change in
                guard change.newValue == true, change.oldValue != true else { return }
                DispatchQueue.main.async {
                    guard let self, self.window?.isVisible == true else { return }
                    self.schedulePlacement()
                    self.onShow?()
                }
            }
            for name in [
                NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didResizeNotification, NSWindow.didMoveNotification,
                NSWindow.didChangeScreenNotification,
            ] {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(windowChanged), name: name, object: window
                )
            }
            schedulePlacement()
        }

        @objc private func windowChanged(_ notification: Notification) {
            schedulePlacement()
        }

        // AppKit can apply its saved position after the SwiftUI view appears.
        // Coalesce layout and presentation notifications on the next main turn.
        func schedulePlacement() {
            guard !pendingPlacement else { return }
            pendingPlacement = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingPlacement = false
                guard let window = self.window, window.isVisible, let screen = window.screen else { return }
                let top = min(screen.visibleFrame.maxY,
                              screen.frame.maxY - max(screen.safeAreaInsets.top, NSStatusBar.system.thickness))
                if let point = MenuBarWindowAnchor.correctedTopLeft(
                    frame: window.frame, menuBottom: top, visibleBottom: screen.visibleFrame.minY
                ) {
                    window.setFrameTopLeftPoint(point)
                }
            }
        }
    }

    static func correctedTopLeft(frame: CGRect, menuBottom: CGFloat, visibleBottom: CGFloat) -> CGPoint? {
        guard !frame.isEmpty, menuBottom > visibleBottom else { return nil }
        // Keep the system's normal menu margin, including rounding at different
        // display scales. Leave enough room for the bottom edge on small screens.
        let gap = menuBottom - frame.maxY
        if (0...12).contains(gap), frame.minY >= visibleBottom { return nil }
        let top = min(menuBottom, max(menuBottom - 4, visibleBottom + frame.height))
        guard abs(top - frame.maxY) >= 1 else { return nil }
        return CGPoint(x: frame.minX, y: top)
    }
}
