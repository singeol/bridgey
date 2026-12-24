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

// Only the four built-in player shortcuts are ever sent to the selected PID.
// The phone supplies an absolute time or volume, never a key code or repeat count.
enum YandexStep: CGKeyCode {
    case quieter = 125, louder = 126, backward = 123, forward = 124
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
        if time != nil, active(.time) != nil { controls.append("seek") }
        if volume != nil, active(.volume) != nil { controls.append("volume") }
        return MediaSnapshot(title: track.1, artist: track.0, playing: toggle == .pause,
            position: Int(time?.value ?? 0), duration: Int(time?.maximum ?? 0),
            volume: volume.map { Int(($0.value / $0.maximum * 100).rounded()) } ?? 0, controls: controls)
    }

    func perform(
        _ command: MediaCommand,
        valid: () -> Bool = { true },
        send: (YandexStep, Int) -> Bool = { _, _ in false },
        settle: () -> Void = { Thread.sleep(forTimeInterval: 0.09) }
    ) -> Bool {
        switch command {
        case .toggle: return active(toggle)?.press() == true
        case .pause:
            // An already paused player must never be toggled back on by a call.
            if toggle == .play { return active(.play) != nil }
            return active(.pause)?.press() == true
        case .previous: return active(.previous)?.press() == true
        case .next: return active(.next)?.press() == true
        case .seek(let seconds):
            return adjust(.time, target: seconds, valid: valid, send: send, settle: settle)
        case .volume(let percent):
            return adjust(.volume, target: percent, valid: valid, send: send, settle: settle)
        }
    }

    private func adjust(_ part: PlayerPart, target: Int, valid: () -> Bool,
                        send: (YandexStep, Int) -> Bool, settle: () -> Void) -> Bool {
        let volume = part == .volume
        guard let element = active(part), let initial = element.slider,
              (0...(volume ? 100 : Int(initial.maximum))).contains(target) else { return false }
        let deadline = ProcessInfo.processInfo.systemUptime + 3.5
        func readPosition() -> Int? {
            guard valid(), ProcessInfo.processInfo.systemUptime < deadline,
                  let current = active(part)?.slider, current.maximum == initial.maximum else { return nil }
            return Int((volume ? current.value / current.maximum * 100 : current.value).rounded())
        }
        guard var position = readPosition() else { return false }
        // Electron can accept an AX write and leave the playback engine unchanged.
        // On a fractional volume slider it can even truncate 0.75 to silence.
        if !volume, initial.writable, abs(target - position) > 1, element.setValue(Double(target)) {
            settle()
            guard let after = readPosition() else { return false }
            position = after
        }
        let step = volume ? 5 : 2
        let limit = volume ? 20 : 240
        let tolerance = volume && (target == 0 || target == 100) ? 0 : step / 2
        var sent = 0
        while abs(target - position) > tolerance {
            let delta = target - position
            let direction: YandexStep = volume ? (delta > 0 ? .louder : .quieter) : (delta > 0 ? .forward : .backward)
            // Probe once before sending a batch. Recompute from the actual value
            // after each batch so ignored presses cannot produce a false success.
            let count = min(sent == 0 ? 1 : 16, max(1, (abs(delta) + step / 2) / step))
            guard sent + count <= limit, abs(delta) <= (limit - sent) * step + tolerance,
                  valid(), send(direction, count) else { return false }
            sent += count
            var updated = position
            for _ in 0..<4 {
                settle()
                guard let value = readPosition() else { return false }
                updated = value
                if abs(updated - position) >= step - (volume ? 1 : 0) || abs(target - updated) <= step / 2 { break }
            }
            guard abs(target - updated) < abs(delta) else { return false }
            position = updated
        }
        return true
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
        func number(_ attribute: String) -> Double? {
            if let value: NSNumber = read(attribute) { return value.doubleValue }
            if let text: String = read(attribute) { return Double(text) }
            return nil
        }
        guard number(kAXMinValueAttribute) == 0, let maximum = number(kAXMaxValueAttribute),
              let value = number(kAXValueAttribute) else { return nil }
        var writable = DarwinBoolean(false)
        let status = AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &writable)
        return YandexSlider(value: value, maximum: maximum,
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
        func valid() -> Bool { stillSelected() && access.granted }
        guard valid() else { return (missing, false) }
        let before = panel.snapshot
        let applied = panel.perform(command, valid: valid, send: { step, count in
            guard valid(), Self.acceptsShortcuts(app) else { return false }
            for _ in 0..<count {
                guard stillSelected(), let down = CGEvent(keyboardEventSource: nil, virtualKey: step.rawValue, keyDown: true),
                      let up = CGEvent(keyboardEventSource: nil, virtualKey: step.rawValue, keyDown: false) else { return false }
                down.flags = []
                up.flags = []
                down.postToPid(pid)
                up.postToPid(pid)
                Thread.sleep(forTimeInterval: 0.008)
            }
            return true
        })
        // Reacquire the panel since a renderer update can replace the slider.
        Thread.sleep(forTimeInterval: 0.15)
        guard valid(), let fresh = YandexPanel(window: root)?.snapshot else { return (missing, false) }
        switch command {
        case .seek(let seconds):
            return (fresh, applied && fresh.duration == before.duration && fresh.title == before.title &&
                    abs(fresh.position - seconds) <= 2)
        case .volume(let percent):
            return (fresh, applied && fresh.controls?.contains("volume") == true && abs(fresh.volume - percent) <= 2)
        default:
            return (fresh, applied)
        }
    }

    private static func acceptsShortcuts(_ app: AXUIElement) -> Bool {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return false }
        let focused = AXNode(raw as! AXUIElement)
        // Arrow keys can navigate search results or move a text cursor.
        return ["AXWebArea", "AXWindow", "AXGroup", "AXButton", "AXStaticText"].contains(focused.role)
    }
}
