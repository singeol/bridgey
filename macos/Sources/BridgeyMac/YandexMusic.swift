import AppKit
import ApplicationServices

// A small, testable subset of macOS Accessibility. Never send global media keys:
// they could control a different player or an unrelated browser tab.
protocol YandexElement {
    var role: String { get }
    var label: String { get }
    var children: [Self] { get }
    var enabled: Bool { get }
    func press() -> Bool
}

private enum PlayerPart: Hashable {
    case panel, toggle, previous, next

    init?(_ label: String) {
        switch label {
        case "Плеер", "Player", "Pleyer": self = .panel
        case "Воспроизведение", "Playback", "Play", "Ijro", "Ойнату": self = .toggle
        case "Пауза", "Pause", "Pauza", "Үзіліс": self = .toggle
        case "Предыдущая песня", "Previous song", "Avvalgi tarona", "Алдыңғы ән": self = .previous
        case "Следующая песня", "Next song", "Keyingi tarona", "Келесі ән": self = .next
        default: return nil
        }
    }
}

struct YandexPanel<Element: YandexElement> {
    private var parts: [PlayerPart: Element] = [:]

    // Many recommendations have a Play button. Only inspect controls inside
    // the named player region, preferring shallow groups over long playlists.
    init?(window: Element, deadline: TimeInterval = ProcessInfo.processInfo.systemUptime + 2) {
        var queue = [window]
        var index = 0
        var panel: Element?
        while index < queue.count, ProcessInfo.processInfo.systemUptime < deadline {
            let element = queue[index]
            index += 1
            let role = element.role
            if role == "AXGroup", PlayerPart(element.label) == .panel {
                panel = element
                break
            }
            if ["AXWindow", "AXGroup", "AXScrollArea", "AXWebArea", "AXSplitGroup"].contains(role) {
                queue += element.children.reversed().prefix(400 - queue.count)
            }
        }
        guard let panel else { return nil }
        queue = panel.children
        index = 0
        while index < queue.count {
            guard queue.count <= 128, ProcessInfo.processInfo.systemUptime < deadline else { return nil }
            let element = queue[index]
            index += 1
            switch element.role {
            case "AXGroup", "AXHeading":
                queue += element.children
            case "AXButton":
                guard let part = PlayerPart(element.label), part != .panel else { continue }
                guard parts[part] == nil else { return nil }
                parts[part] = element
            default: continue
            }
        }
        guard parts[.toggle] != nil, parts[.previous] != nil || parts[.next] != nil else { return nil }
    }

    private func active(_ part: PlayerPart) -> Element? {
        guard let element = parts[part], element.enabled, PlayerPart(element.label) == part else { return nil }
        return element
    }

    // The renderer can keep an old track, position and Play/Pause label in
    // Accessibility. Both labels identify the same button, never its state.
    var snapshot: MediaSnapshot {
        var controls = [String]()
        if active(.toggle) != nil { controls.append("toggle") }
        if active(.previous) != nil { controls.append("previous") }
        if active(.next) != nil { controls.append("next") }
        return MediaSnapshot(controls: controls)
    }

    func perform(_ command: MediaCommand) -> Bool {
        switch command {
        case .toggle: return active(.toggle)?.press() == true
        case .previous: return active(.previous)?.press() == true
        case .next: return active(.next)?.press() == true
        case .play, .pause, .seek, .volume: return false
        }
    }
}

private struct AXNode: YandexElement {
    let element: AXUIElement

    init(_ element: AXUIElement) {
        self.element = element
        AXUIElementSetMessagingTimeout(element, 0.15)
    }

    private func read<T>(_ attribute: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? T
    }

    var role: String { read(kAXRoleAttribute) ?? "" }
    var label: String {
        for attribute in [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute] {
            if let value: String = read(attribute), !value.isEmpty { return value }
        }
        return ""
    }
    var children: [AXNode] {
        var values: CFArray?
        guard AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, 128, &values) == .success,
              let elements = values as? [AXUIElement] else { return [] }
        return elements.map(AXNode.init)
    }
    var enabled: Bool { read(kAXEnabledAttribute) ?? false }
    func press() -> Bool {
        AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }
}

enum YandexMusicAccess {
    case accessibility, protectionOverride, selectedApps

    static var current: Self {
        if #available(macOS 27.3, *) { return .selectedApps }
        if #available(macOS 27.0, *) { return .protectionOverride }
        return .accessibility
    }

    var instructions: String {
        switch self {
        case .selectedApps:
            return "Privacy & Security → System & App Protection Override. Click +, select Bridgey, then Choose Apps and allow only Yandex Music."
        case .protectionOverride:
            return "Privacy & Security → System & App Protection Override. Enable Bridgey. If missing, add it with +. This grants system-wide control."
        case .accessibility:
            return "Privacy & Security → Accessibility. Enable Bridgey. If missing, add it with +. This grants system-wide control."
        }
    }

    // Public AX option keys as strings so the app can be built with pre-27.3 SDKs.
    // A global AXIsProcessTrusted() result can reflect access to an unrelated app.
    func options(prompt: Bool) -> [String: Any] {
        var result = [String: Any]()
        if self == .selectedApps {
            result["AXTrustedCheckOptionTargetBundleIdentifier"] = MediaPlayer.yandexBundleID
        }
        if prompt { result["AXTrustedCheckOptionPrompt"] = true }
        return result
    }

    var granted: Bool {
        AXIsProcessTrustedWithOptions(options(prompt: false) as CFDictionary)
    }

    @MainActor
    func openSettings() -> Bool {
        // A request can just register Bridgey under the + menu without a visible alert.
        _ = AXIsProcessTrustedWithOptions(options(prompt: true) as CFDictionary)
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return false }
        return NSWorkspace.shared.open(url)
    }
}

enum YandexMusic {
    static func run(pid: pid_t, command: MediaCommand?, stillSelected: () -> Bool) -> (snapshot: MediaSnapshot, success: Bool) {
        let missing = MediaSnapshot(detail: "Open the Yandex Music desktop player on your Mac and select a track")
        let access = YandexMusicAccess.current
        guard access.granted else {
            return (MediaSnapshot(detail: "On your Mac, open System Settings → " + access.instructions), false)
        }
        guard stillSelected() else { return (missing, false) }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        // Electron exposes its web content to assistive clients through this attribute.
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        var windows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows) == .success,
              let windows = windows as? [AXUIElement], let window = windows.first else { return (missing, false) }
        let root = AXNode(window)
        guard let panel = YandexPanel(window: root) else { return (missing, false) }
        guard let command else { return (panel.snapshot, true) }
        guard stillSelected(), access.granted else { return (missing, false) }
        let applied = panel.perform(command)
        // The renderer may replace buttons when changing tracks. A failed
        // refresh after a successful press must not cause a second toggle.
        guard stillSelected(), access.granted else { return (missing, false) }
        return (YandexPanel(window: root)?.snapshot ?? panel.snapshot, applied)
    }
}
