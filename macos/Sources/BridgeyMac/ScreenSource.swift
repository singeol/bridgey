import AppKit
import ScreenCaptureKit
import SwiftUI

// Local selection only. No window names, process IDs or display IDs go over the wire.
enum ShareTarget: Hashable {
    case display(CGDirectDisplayID)
    case window(CGWindowID, pid_t)

    var displayID: CGDirectDisplayID? {
        if case .display(let id) = self { return id }
        return nil
    }

    static func windowID(_ id: CGWindowID, owner: pid_t, layer: Int, visible: Bool) -> ShareTarget? {
        guard visible, layer == 0, owner > 0, owner != ProcessInfo.processInfo.processIdentifier else { return nil }
        return .window(id, owner)
    }

    static func captureSize(_ size: CGSize, edge: Int) -> (width: Int, height: Int)? {
        let longest = max(size.width, size.height)
        guard size.width.isFinite, size.height.isFinite, min(size.width, size.height) >= 2, edge >= 2 else { return nil }
        let ratio = min(1, CGFloat(edge) / longest)
        return (max(2, Int(size.width * ratio) & ~1), max(2, Int(size.height * ratio) & ~1))
    }

    @MainActor var screen: NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
        }
    }

    // Revalidate after the peer accepts. A disappearing window can never widen a grant.
    @MainActor func resolve(in content: SCShareableContent) -> (filter: SCContentFilter, size: CGSize)? {
        switch self {
        case .display(let id):
            let pid = ProcessInfo.processInfo.processIdentifier
            guard let display = content.displays.first(where: { $0.displayID == id }),
                  let app = content.applications.first(where: { $0.processID == pid })
                    ?? content.windows.compactMap(\.owningApplication).first(where: { $0.processID == pid })
            else { return nil }
            let filter = SCContentFilter(display: display, excludingApplications: [app], exceptingWindows: [])
            return (filter, CGSize(width: display.width, height: display.height))
        case .window:
            guard let window = content.windows.first(where: { $0.shareTarget == self }) else { return nil }
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let size = window.frame.size
            if #available(macOS 14, *) {
                let scale = CGFloat(filter.pointPixelScale)
                return (filter, CGSize(width: size.width * scale, height: size.height * scale))
            }
            return (filter, size)
        }
    }
}

private extension SCWindow {
    var shareTarget: ShareTarget? {
        guard let app = owningApplication, frame.width >= 2, frame.height >= 2 else { return nil }
        return ShareTarget.windowID(windowID, owner: app.processID, layer: windowLayer, visible: isOnScreen)
    }
}

struct ShareSource: Identifiable {
    let id: ShareTarget
    let label: String

    static func defaultDisplay(in sources: [ShareSource], main: CGDirectDisplayID) -> ShareTarget? {
        let displays = sources.compactMap { $0.id.displayID }
        return (displays.contains(main) ? main : displays.first).map(ShareTarget.display)
    }

    static func permits(_ id: ShareTarget?, window: Bool, in sources: [ShareSource]) -> Bool {
        guard let id, (id.displayID == nil) == window else { return false }
        return sources.contains { $0.id == id }
    }

    @MainActor static func list(_ content: SCShareableContent) -> [ShareSource] {
        let displays = content.displays.enumerated().map { index, display in
            let id = ShareTarget.display(display.displayID)
            let name = id.screen?.localizedName ?? L10n.text("ui.mac_display", fallback: "Display")
            return ShareSource(id: id, label: "\(index + 1). \(name) · \(display.width) × \(display.height)")
        }
        let windows = content.windows.compactMap { window -> ShareSource? in
            guard let id = window.shareTarget, let app = window.owningApplication else { return nil }
            let title = window.title?.split(whereSeparator: \.isNewline).joined(separator: " ") ?? ""
            let detail = title.isEmpty ? "#\(window.windowID)" : String(title.prefix(100))
            return ShareSource(id: id, label: "\(app.applicationName) — \(detail)")
        }.sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        // Browser windows can have identical titles. Keep the menu choices distinguishable.
        let counts = Dictionary(grouping: windows, by: \.label)
        return displays + windows.map { source in
            guard let matches = counts[source.label], matches.count > 1,
                  let index = matches.firstIndex(where: { $0.id == source.id }) else { return source }
            return ShareSource(id: source.id, label: "\(index + 1). \(source.label)")
        }
    }
}

struct ScreenSourcePicker: View {
    @ObservedObject var share: ScreenShare

    var body: some View {
        let display = L10n.text("ui.mac_display", fallback: "Display")
        let window = L10n.text("ui.mac_window", fallback: "Window")
        let singleWindow = share.singleWindow
        Picker("", selection: Binding(get: { share.singleWindow }, set: { selected in
            share.singleWindow = selected
            share.selected = selected ? nil : share.defaultDisplay
        })) {
            Text(display).tag(false)
            Text(window).tag(true)
        }
        .labelsHidden().pickerStyle(.segmented)
        if let sources = share.sources {
            let options = sources.filter { ($0.id.displayID == nil) == singleWindow }
            Picker(singleWindow ? window : display, selection: $share.selected) {
                if options.isEmpty {
                    Text(L10n.text("ui.mac_no_source", fallback: "Source unavailable. Choose again.")).tag(ShareTarget?.none)
                } else if singleWindow {
                    Text(L10n.text("ui.mac_pick_window", fallback: "Choose a window…")).tag(ShareTarget?.none)
                }
                ForEach(options) { source in
                    Text(verbatim: source.label).lineLimit(1).truncationMode(.middle).tag(Optional(source.id))
                }
            }.labelsHidden().pickerStyle(.menu).frame(maxWidth: .infinity).disabled(options.isEmpty)
        } else {
            ProgressView().controlSize(.small)
        }
        Text(singleWindow
             ? L10n.text("ui.mac_window_warning", fallback: "Only the selected window will be visible.")
             : L10n.text("ui.mac_screen_warning", fallback: "The whole display, including notifications, will be visible."))
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
    }
}
