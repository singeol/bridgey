import AppKit
import SwiftUI

struct StopSharingButton: View {
    let stop: () -> Void
    var body: some View {
        Button(action: stop) {
            Label(L10n.text("ui.screen_stop", fallback: "Stop"), systemImage: "stop.fill")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Color(red: 0.81, green: 0.12, blue: 0.17), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

struct ChangeSharingButton: View {
    let change: () -> Void
    var body: some View {
        Button(action: change) {
            Label(L10n.text("ui.mac_change_source", fallback: "Switch"), systemImage: "arrow.triangle.2.circlepath")
        }
    }
}

// A borderless, non-activating panel has no title bar. Handle dragging only
// over the grip and source label, leaving Switch, Stop and Hide as buttons.
private struct SharingGrip: NSViewRepresentable {
    let dropped: (NSPanel, NSPoint) -> Void

    func makeNSView(context: Context) -> SharingDragView { SharingDragView() }
    func updateNSView(_ view: SharingDragView, context: Context) { view.dropped = dropped }
}

final class SharingDragView: NSView {
    var dropped: ((NSPanel, NSPoint) -> Void)?
    private var anchor: NSPoint?
    private var dragged = false

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: anchor == nil ? .openHand : .closedHand) }

    override func mouseDown(with event: NSEvent) {
        anchor = event.locationInWindow
        dragged = false
        window?.invalidateCursorRects(for: self)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let anchor, let window else { return }
        let pointer = window.convertPoint(toScreen: event.locationInWindow)
        // Do not clamp mid-drag: the grip must be able to cross a display seam.
        window.setFrameOrigin(NSPoint(x: pointer.x - anchor.x, y: pointer.y - anchor.y))
        dragged = true
    }

    override func mouseUp(with event: NSEvent) {
        anchor = nil
        window?.invalidateCursorRects(for: self)
        if dragged, let panel = window as? NSPanel {
            dropped?(panel, panel.convertPoint(toScreen: event.locationInWindow))
        }
        dragged = false
    }
}

struct SharingPosition {
    let display: CGDirectDisplayID
    let offset: CGPoint

    static func origin(size: CGSize, in visible: CGRect, offset: CGPoint? = nil) -> CGPoint {
        let dx = max(0, visible.width - size.width)
        let dy = max(0, visible.height - size.height)
        return CGPoint(x: visible.minX + min(dx, max(0, offset?.x ?? dx / 2)),
                       y: visible.minY + min(dy, max(0, offset?.y ?? 18)))
    }
}

private struct ScreenSharingPill: View {
    @ObservedObject var indicator: ScreenSharingIndicator
    let window: Bool
    let change: () -> Void
    let stop: () -> Void
    let hide: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 7) {
                VStack(spacing: 3) {
                    ForEach(0..<3, id: \.self) { _ in
                        HStack(spacing: 3) {
                            Circle().frame(width: 3, height: 3)
                            Circle().frame(width: 3, height: 3)
                        }
                    }
                }.foregroundStyle(.secondary).accessibilityHidden(true)
                Group {
                    if indicator.paused {
                        Image(systemName: "pause.fill").foregroundStyle(.orange)
                    } else {
                        Circle().fill(.green).frame(width: 8, height: 8)
                            .accessibilityLabel(L10n.text("ui.screen_sending", fallback: "Sharing your screen"))
                    }
                }.frame(width: 14)
                Label(window ? L10n.text("ui.mac_window", fallback: "Window") : L10n.text("ui.mac_display", fallback: "Display"),
                      systemImage: window ? "macwindow" : "display")
                    .font(.callout.weight(.medium))
            }
            .frame(height: 32)
            .overlay(SharingGrip(dropped: indicator.dropped))
            .help(L10n.text("ui.mac_move_controls", fallback: "Drag to move the sharing controls"))
            Divider().frame(height: 18)
            ChangeSharingButton(change: change)
            StopSharingButton(stop: stop)
            Button(action: hide) {
                Image(systemName: "chevron.down").frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.text("ui.mac_hide_controls", fallback: "Hide in the menu bar"))
            .accessibilityLabel(L10n.text("ui.mac_hide_controls", fallback: "Hide in the menu bar"))
        }
        .padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 9)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.secondary.opacity(0.25)))
        .fixedSize()
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            indicator.reposition()
        }
    }
}

// Only an explicit user action can collapse the bar. Both actions stay in the menu.
@MainActor
final class ScreenSharingIndicator: ObservableObject {
    @Published var paused = false
    var sourceDisplay: CGDirectDisplayID?
    private var panel: NSPanel?
    private var moved: SharingPosition?

    func dropped(_ popup: NSPanel, at pointer: NSPoint) {
        guard panel === popup,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? popup.screen ?? NSScreen.main,
              let id = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        else { return }
        let visible = screen.visibleFrame
        moved = SharingPosition(display: id, offset: CGPoint(x: popup.frame.minX - visible.minX, y: popup.frame.minY - visible.minY))
        reposition()
    }

    func reposition() {
        guard let panel else { return }
        let preferred = moved.flatMap { ShareTarget.screen($0.display) }
        if preferred == nil { moved = nil }
        guard let screen = preferred ?? sourceDisplay.flatMap({ ShareTarget.screen($0) }) ?? NSScreen.main else { return }
        panel.setFrameOrigin(SharingPosition.origin(size: panel.frame.size, in: screen.visibleFrame, offset: moved?.offset))
    }

    func show(target: ShareTarget, change: @escaping () -> Void, stop: @escaping () -> Void) {
        hide()
        let host = FirstClickHostingView(rootView: ScreenSharingPill(
            indicator: self, window: target.displayID == nil, change: change, stop: stop,
            hide: { [weak self] in self?.hide() }))
        let size = host.fittingSize
        let popup = RemoteControlIndicator.overlayPanel(size: size)
        popup.level = .statusBar
        popup.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        popup.isMovable = true
        popup.isMovableByWindowBackground = false
        popup.contentView = host
        panel = popup
        reposition()
        popup.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }

    func endSession() {
        hide()
        moved = nil
        sourceDisplay = nil
    }
}
