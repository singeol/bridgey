import AppKit
import ApplicationServices

// A small, testable subset of macOS Accessibility. Never send global media keys:
// they could control a different player or an unrelated browser tab.
protocol YandexElement {
    var role: String { get }
    var label: String { get }
    var children: [Self] { get }
    var enabled: Bool { get }
    var slider: YandexSlider? { get }
    func press() -> Bool
    func setValue(_ value: Double) -> Bool
}

struct YandexSlider {
    let value: Double
    let maximum: Double
    let writable: Bool

    init?(value: Double, maximum: Double, writable: Bool) {
        guard maximum.isFinite, maximum > 0, maximum <= 604800, (0...maximum).contains(value) else { return nil }
        self.value = value
        self.maximum = maximum
        self.writable = writable
    }
}

private enum PlayerPart: Hashable {
    case panel, play, pause, previous, next, time, volume

    init?(_ label: String) {
        switch label {
        case "Плеер", "Player", "Pleyer": self = .panel
        case "Воспроизведение", "Playback", "Play", "Ijro", "Ойнату": self = .play
        case "Пауза", "Pause", "Pauza", "Үзіліс": self = .pause
        case "Предыдущая песня", "Previous song", "Avvalgi tarona", "Алдыңғы ән": self = .previous
        case "Следующая песня", "Next song", "Keyingi tarona", "Келесі ән": self = .next
        case "Управление таймкодом", "Manage time code", "Taymkod bilan boshqarish", "Таймкодты басқару": self = .time
        case "Управление громкостью", "Manage volume", "Tovush balandligini boshqarish", "Дауыс деңгейін басқару": self = .volume
        default: return nil
        }
    }
}

struct YandexPanel<Element: YandexElement> {
    private var parts: [PlayerPart: Element] = [:]
    private var track = ("", "")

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
            case "AXStaticText":
                let text = element.label
                if let separator = text.range(of: " — ") {
                    track = (String(text[..<separator.lowerBound].prefix(256)), String(text[separator.upperBound...].prefix(256)))
                }
            case "AXButton", "AXSlider":
                guard let part = PlayerPart(element.label), part != .panel else { continue }
                let isSlider = part == .time || part == .volume
                guard element.role == (isSlider ? "AXSlider" : "AXButton"), parts[part] == nil else { return nil }
                parts[part] = element
            default: continue
            }
        }
        guard (parts[.play] != nil) != (parts[.pause] != nil),
              parts[.previous] != nil || parts[.next] != nil || parts[.time] != nil else { return nil }
    }

    private func active(_ part: PlayerPart) -> Element? {
        guard let element = parts[part], element.enabled, PlayerPart(element.label) == part else { return nil }
        return element
    }

    private var toggle: PlayerPart { parts[.pause] != nil ? .pause : .play }

    var snapshot: MediaSnapshot {
        let time = parts[.time]?.slider
        let volume = parts[.volume]?.slider
        var controls = [String]()
        if active(toggle) != nil { controls.append("toggle") }
        if active(.previous) != nil { controls.append("previous") }
        if active(.next) != nil { controls.append("next") }
        if time?.writable == true, active(.time) != nil { controls.append("seek") }
        if volume?.writable == true, active(.volume) != nil { controls.append("volume") }
        return MediaSnapshot(title: track.1, artist: track.0, playing: toggle == .pause,
            position: Int(time?.value ?? 0), duration: Int(time?.maximum ?? 0),
            volume: volume.map { Int(($0.value / $0.maximum * 100).rounded()) } ?? 0, controls: controls)
    }

    func perform(_ command: MediaCommand) -> Bool {
        switch command {
        case .toggle: return active(toggle)?.press() == true
        case .pause:
            // An already paused player must never be toggled back on by a call.
            if toggle == .play { return active(.play) != nil }
            return active(.pause)?.press() == true
        case .previous: return active(.previous)?.press() == true
        case .next: return active(.next)?.press() == true
        case .seek(let seconds):
            guard let element = active(.time), let slider = element.slider, slider.writable,
                  (0...slider.maximum).contains(Double(seconds)) else { return false }
            return element.setValue(Double(seconds))
        case .volume(let percent):
            guard (0...100).contains(percent), let element = active(.volume),
                  let slider = element.slider, slider.writable else { return false }
            return element.setValue(slider.maximum * Double(percent) / 100)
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
    var slider: YandexSlider? {
        guard let minimum: NSNumber = read(kAXMinValueAttribute), minimum.doubleValue == 0,
              let maximum: NSNumber = read(kAXMaxValueAttribute),
              let value: NSNumber = read(kAXValueAttribute) else { return nil }
        var writable = DarwinBoolean(false)
        let status = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &writable)
        return YandexSlider(value: value.doubleValue, maximum: maximum.doubleValue,
                            writable: status == .success && writable.boolValue)
    }

    func press() -> Bool {
        AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
    }

    func setValue(_ value: Double) -> Bool {
        AXUIElementSetAttributeValue(element, kAXValueAttribute as CFString, NSNumber(value: value)) == .success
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
        guard stillSelected(), access.granted, panel.perform(command) else { return (panel.snapshot, false) }
        // The desktop player updates its controls asynchronously after a press.
        Thread.sleep(forTimeInterval: 0.15)
        return (YandexPanel(window: root)?.snapshot ?? missing, true)
    }
}
