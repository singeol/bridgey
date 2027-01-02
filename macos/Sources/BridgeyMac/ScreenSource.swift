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
        guard let displayID else { return nil }
        return Self.screen(displayID)
    }

    @MainActor static func screen(_ id: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }
    }

    // Both frames are in ScreenCaptureKit coordinates. Do not mix them with
    // AppKit's bottom-left screen coordinates on stacked displays.
    static func largestOverlap(_ window: CGRect, displays: [(CGDirectDisplayID, CGRect)]) -> CGDirectDisplayID? {
        var best: CGDirectDisplayID?
        var area: CGFloat = 0
        for (id, frame) in displays {
            let overlap = frame.intersection(window)
            if !overlap.isEmpty, overlap.width * overlap.height > area {
                area = overlap.width * overlap.height
                best = id
            }
        }
        return best
    }

    @MainActor func controlsDisplay(in snapshot: SCShareableContent?) -> CGDirectDisplayID? {
        if let displayID { return displayID }
        guard let snapshot, let window = snapshot.windows.first(where: { $0.shareTarget == self }) else { return nil }
        return Self.largestOverlap(window.frame, displays: snapshot.displays.map { ($0.displayID, $0.frame) })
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

// Android 61–62 uses one decoder size per viewing session. Keep it even
// when the new source is smaller or has a different aspect ratio.
struct ShareCanvas {
    private var dimensions: (width: Int, height: Int)?

    mutating func size(for size: CGSize, edge: Int) -> (width: Int, height: Int)? {
        guard let valid = ShareTarget.captureSize(size, edge: edge) else { return nil }
        if dimensions == nil { dimensions = valid }
        return dimensions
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

    static func filtered(_ choices: [Self], displays: Bool, query: String) -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return choices.filter {
            if displays { return $0.id.displayID != nil }
            return $0.id.displayID == nil && (term.isEmpty || $0.label.localizedCaseInsensitiveContains(term))
        }
    }

    static func permits(_ id: ShareTarget?, in sources: [ShareSource]) -> Bool {
        guard let id else { return false }
        return sources.contains { $0.id == id }
    }

    var symbol: String { id.displayID == nil ? "macwindow" : "display" }

    var title: String {
        if id.displayID != nil { return L10n.text("ui.mac_display", fallback: "Display") }
        return label.components(separatedBy: " — ").first ?? label
    }

    var detail: String {
        guard id.displayID == nil, let split = label.range(of: " — ") else { return label }
        return String(label[split.upperBound...])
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
