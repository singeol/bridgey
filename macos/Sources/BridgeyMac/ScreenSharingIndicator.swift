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

private struct ScreenSharingPill: View {
    @ObservedObject var indicator: ScreenSharingIndicator
    let window: Bool
    let change: () -> Void
    let stop: () -> Void
    let hide: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if indicator.paused {
                    Image(systemName: "pause.fill").foregroundStyle(.orange)
                } else {
                    Circle().fill(.green).frame(width: 8, height: 8).accessibilityHidden(true)
                }
            }.frame(width: 14)
            Label(window ? L10n.text("ui.mac_window", fallback: "Window") : L10n.text("ui.mac_display", fallback: "Display"),
                  systemImage: window ? "macwindow" : "display")
                .font(.callout.weight(.medium))
                .help(L10n.text("ui.screen_sending", fallback: "Sharing your screen"))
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
    }
}

// Only an explicit user action can collapse the bar. Both actions stay in the menu.
@MainActor
final class ScreenSharingIndicator: ObservableObject {
    @Published var paused = false
    private var panel: NSPanel?

    func show(target: ShareTarget, change: @escaping () -> Void, stop: @escaping () -> Void) {
        hide()
        guard let visible = (target.screen ?? NSScreen.main)?.visibleFrame else { return }
        let host = FirstClickHostingView(rootView: ScreenSharingPill(
            indicator: self, window: target.displayID == nil, change: change, stop: stop,
            hide: { [weak self] in self?.hide() }))
        let size = host.fittingSize
        let popup = RemoteControlIndicator.overlayPanel(size: size)
        popup.level = .statusBar
        popup.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        popup.isMovable = true
        popup.isMovableByWindowBackground = true
        popup.contentView = host
        popup.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 18))
        popup.orderFrontRegardless()
        panel = popup
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}
