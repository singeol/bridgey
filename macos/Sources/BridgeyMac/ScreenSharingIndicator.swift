import AppKit
import SwiftUI

struct StopSharingButton: View {
    let stop: () -> Void
    var body: some View {
        Button(action: stop) {
            Label(L10n.text("ui.screen_stop", fallback: "Stop"), systemImage: "stop.fill")
        }
        .buttonStyle(.borderedProminent).tint(.red)
    }
}

private struct ScreenSharingPill: View {
    let stop: () -> Void
    let hide: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Label(L10n.text("ui.screen_sending", fallback: "Sharing your screen"), systemImage: "airplayvideo")
                .font(.callout.weight(.medium))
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

// Stop remains in the Bridgey menu for the entire session, even after this hint hides.
@MainActor
final class ScreenSharingIndicator {
    private var panel: NSPanel?

    func show(on screen: NSScreen?, stop: @escaping () -> Void) {
        hide()
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
        let host = FirstClickHostingView(rootView: ScreenSharingPill(stop: stop, hide: { [weak self] in self?.hide() }))
        let size = host.fittingSize
        let popup = RemoteControlIndicator.overlayPanel(size: size)
        popup.level = .floating
        popup.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        popup.isMovable = true
        popup.isMovableByWindowBackground = true
        popup.contentView = host
        popup.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.minY + 18))
        popup.orderFrontRegardless()
        panel = popup
        hideWhenIdle(popup, after: 6)
    }

    private func hideWhenIdle(_ popup: NSPanel, after delay: Double = 1) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self, weak popup] in
            guard let self, let popup, self.panel === popup else { return }
            if popup.frame.contains(NSEvent.mouseLocation) { self.hideWhenIdle(popup) }
            else { self.hide() }
        }
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }
}
