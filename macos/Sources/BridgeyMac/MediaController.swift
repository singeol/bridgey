import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum MediaPlayer: String, CaseIterable, Identifiable {
    case off, music, spotify, yandexMusic
    static let yandexBundleID = "ru.yandex.desktop.music"
    var id: String { rawValue }
    var supportsPlaybackState: Bool { self == .music || self == .spotify }
    var supportsCallPause: Bool { supportsPlaybackState }

    // An updated phone echoes the player that was on screen. This value
    // can reject a stale action but can never change the local selection.
    func accepts(expectedPlayer: Any?) -> Bool {
        expectedPlayer == nil || (expectedPlayer as? String) == title
    }
    var title: String {
        switch self {
        case .off: "Off"
        case .music: "Music"
        case .spotify: "Spotify"
        case .yandexMusic: "Yandex Music"
        }
    }
    var bundleID: String? {
        switch self {
        case .off: nil
        case .music: "com.apple.Music"
        case .spotify: "com.spotify.client"
        case .yandexMusic: Self.yandexBundleID
        }
    }
}

struct MediaSnapshot {
    var title = ""
    var artist = ""
    var playing = false
    var position = 0
    var duration = 0
    var volume = 0
    var detail = ""
    var artwork: String? = nil
    var controls: [String]? = nil
    func payload(player: MediaPlayer) -> [String: Any] {
        var value: [String: Any] = ["version": 1, "player": player.title, "title": title, "artist": artist,
         "playing": playing, "position": position, "duration": duration, "volume": volume, "detail": detail]
        if player.supportsPlaybackState { value["explicitPlayback"] = true }
        if let artwork { value["artwork"] = artwork }
        if let controls { value["controls"] = controls }
        return value
    }
}

enum MediaCommand: Equatable {
    case toggle, play, pause, next, previous, seek(Int), volume(Int)

    init?(_ action: String, value: String) {
        switch action {
        case "toggle": self = .toggle
        case "play": self = .play
        case "pause": self = .pause
        case "next": self = .next
        case "previous": self = .previous
        case "seek":
            guard let seconds = Int(value), (0...604800).contains(seconds) else { return nil }
            self = .seek(seconds)
        case "volume":
            guard let volume = Int(value), (0...100).contains(volume) else { return nil }
            self = .volume(volume)
        default: return nil
        }
    }

    var script: String {
        switch self {
        case .toggle: "playpause"
        case .play: "play"
        case .pause: "pause"
        case .next: "next track"
        case .previous: "previous track"
        case .seek(let seconds): "set player position to \(seconds)"
        case .volume(let volume): "set sound volume to \(volume)"
        }
    }
}

// Only fixed scripts and validated integer operands reach osascript. No remote source code.
private func runMediaScript(_ source: String, limit: Int = 8192) -> String? {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = ["-e", source]
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
    do { try process.run() } catch { return nil }
    DispatchQueue.global().asyncAfter(deadline: .now() + 4, execute: deadline)
    var data = Data()
    while let chunk = try? pipe.fileHandleForReading.read(upToCount: 8192), !chunk.isEmpty {
        guard data.count + chunk.count <= limit else {
            pipe.fileHandleForReading.closeFile()
            process.terminate()
            process.waitUntilExit()
            deadline.cancel()
            return nil
        }
        data.append(chunk)
    }
    process.waitUntilExit()
    deadline.cancel()
    guard process.terminationStatus == 0 else { return nil }
    return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .newlines)
}

// osascript prints raw Apple-event data as «data TYPE<hex>». Never read player files directly.
func mediaArtworkData(_ descriptor: String) -> Data? {
    guard descriptor.utf8.count <= 2_100_000, descriptor.hasPrefix("«data "), descriptor.hasSuffix("»") else { return nil }
    let hex = descriptor.dropFirst(10).dropLast()
    guard !hex.isEmpty, hex.count.isMultiple(of: 2) else { return nil }
    var bytes = Data()
    var index = hex.startIndex
    while index < hex.endIndex {
        let end = hex.index(index, offsetBy: 2)
        guard let byte = UInt8(hex[index..<end], radix: 16) else { return nil }
        bytes.append(byte); index = end
    }
    return bytes
}

private func smallMediaArtwork(_ descriptor: String) -> String? {
    guard let data = mediaArtworkData(descriptor),
          let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 128,
            kCGImageSourceCreateThumbnailWithTransform: true,
          ] as CFDictionary) else { return nil }
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
    guard CGImageDestinationFinalize(destination), output.length <= 16384 else { return nil }
    return (output as Data).base64EncodedString()
}

@MainActor
final class MediaController: ObservableObject {
    @Published var player: MediaPlayer {
        didSet {
            UserDefaults.standard.set(player.rawValue, forKey: "media.player")
            reset()
            refresh()
        }
    }
    @Published var pauseForCalls: Bool {
        didSet { UserDefaults.standard.set(pauseForCalls, forKey: "media.pauseForCalls") }
    }
    @Published private(set) var snapshot = MediaSnapshot()
    var onState: ([String: Any]) -> Void = { _ in }
    var allowed: () -> Bool = { false }
    private var busy = false
    private var generation = 0
    private var followUp: DispatchWorkItem?
    private var deferredCommand: (MediaCommand, (Bool) -> Void)?
    private var callActive = false
    private var pendingPause = false
    private let queue = DispatchQueue(label: "dev.bridgey.media")

    init() {
        player = MediaPlayer(rawValue: UserDefaults.standard.string(forKey: "media.player") ?? "") ?? .off
        pauseForCalls = UserDefaults.standard.bool(forKey: "media.pauseForCalls")
    }

    func refresh() { perform(nil, completion: { _ in }) }
    func command(action: String, value: String, completion: @escaping (Bool) -> Void) {
        guard let command = MediaCommand(action, value: value) else { completion(false); return }
        perform(command, completion: completion)
    }
    func callChanged(active: Bool) {
        let shouldPause = active && !callActive && pauseForCalls && player.supportsCallPause
        callActive = active
        if !active { pendingPause = false }
        if shouldPause {
            if busy { pendingPause = true }
            else { command(action: "pause", value: "", completion: { _ in }) }
        }
    }
    func reset() {
        generation += 1
        followUp?.cancel()
        followUp = nil
        let pending = deferredCommand
        deferredCommand = nil
        pending?.1(false)
        pendingPause = false
        snapshot = MediaSnapshot()
    }

    private func perform(_ command: MediaCommand?, completion: @escaping (Bool) -> Void) {
        guard allowed() else { snapshot = MediaSnapshot(); completion(false); return }
        guard let bundleID = player.bundleID else {
            snapshot = MediaSnapshot(detail: "Select a player in Mac Settings → Media")
            onState(snapshot.payload(player: .off)); completion(false); return
        }
        if busy {
            if let command, deferredCommand == nil {
                deferredCommand = (command, completion)
            } else {
                completion(false)
            }
            return
        }
        followUp?.cancel()
        followUp = nil
        let selected = player
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
            snapshot = MediaSnapshot(detail: "Open \(selected.title) on your Mac")
            onState(snapshot.payload(player: selected)); completion(false); return
        }
        busy = true
        let epoch = generation
        let previous = snapshot
        let pid = app.processIdentifier
        queue.async {
            // The serial queue can outlive a session or a change of player.
            func stillSelected() -> Bool {
                DispatchQueue.main.sync {
                    self.generation == epoch && self.player == selected && self.allowed() &&
                    NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundleID
                }
            }
            if selected == .yandexMusic {
                let result = YandexMusic.run(pid: pid, command: command, stillSelected: stillSelected)
                DispatchQueue.main.async {
                    self.finish(result.snapshot, selected: selected, epoch: epoch)
                    completion(result.success && self.generation == epoch && self.allowed() && self.player == selected)
                }
                return
            }
            guard stillSelected() else {
                DispatchQueue.main.async {
                    self.finish(MediaSnapshot(detail: "Refresh the selected player on your Mac"), selected: selected, epoch: epoch)
                    completion(false)
                }
                return
            }
            let prefix = "with timeout of 3 seconds\n tell application id \"\(bundleID)\"\n"
            let suffix = "\n end tell\nend timeout"
            let success = command.map { runMediaScript(prefix + $0.script + suffix) != nil } ?? true
            if command != nil {
                DispatchQueue.main.async {
                    completion(success && epoch == self.generation && self.allowed() && self.player == selected)
                }
            }
            let duration = selected == .spotify ? "(duration of current track) / 1000" : "duration of current track"
            let source = prefix + """
                set sep to ASCII character 31
                set t to ""
                set a to ""
                set d to 0
                set p to 0
                try
                    set t to name of current track
                    set a to artist of current track
                    set d to \(duration)
                    set p to player position
                end try
                if (count t) > 256 then set t to text 1 thru 256 of t
                if (count a) > 256 then set a to text 1 thru 256 of a
                return t & sep & a & sep & (player state as text) & sep & (p as integer) & sep & (d as integer) & sep & sound volume
                """ + suffix
            let output = stillSelected() ? runMediaScript(source) : nil
            let fields = output?.components(separatedBy: "\u{1f}") ?? []
            var result = MediaSnapshot(detail: "Allow Bridgey in System Settings → Privacy & Security → Automation")
            if fields.count == 6 {
                result = MediaSnapshot(title: String(fields[0].prefix(256)), artist: String(fields[1].prefix(256)),
                    playing: fields[2] == "playing", position: min(max(Int(fields[3]) ?? 0, 0), 604800),
                    duration: min(max(Int(fields[4]) ?? 0, 0), 604800), volume: min(max(Int(fields[5]) ?? 0, 0), 100))
                if selected == .music && !result.title.isEmpty {
                    if previous.title == result.title && previous.artist == result.artist &&
                        previous.duration == result.duration && (previous.artwork != nil || command == nil) {
                        result.artwork = previous.artwork
                    } else if stillSelected(), let art = runMediaScript(prefix + "return raw data of artwork 1 of current track" + suffix, limit: 2_100_000) {
                        result.artwork = smallMediaArtwork(art)
                    }
                }
            }
            let snapshot = result
            DispatchQueue.main.async {
                self.finish(snapshot, selected: selected, epoch: epoch, confirm: command != nil && success)
                if command == nil { completion(output != nil && epoch == self.generation && self.allowed()) }
            }
        }
    }

    private func finish(_ result: MediaSnapshot, selected: MediaPlayer, epoch: Int, confirm: Bool = false) {
        busy = false
        guard allowed() else { return }
        guard generation == epoch, player == selected else {
            refresh()
            return
        }
        snapshot = result
        onState(snapshot.payload(player: selected))
        if pendingPause && callActive && pauseForCalls && selected.supportsCallPause {
            pendingPause = false
            command(action: "pause", value: "", completion: { _ in })
        } else if let pending = deferredCommand {
            deferredCommand = nil
            perform(pending.0, completion: pending.1)
        } else if confirm && selected.supportsPlaybackState && result.detail.isEmpty {
            // A successful Apple event may return before the player switches tracks.
            // Sample once more, without repeating the command.
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.generation == epoch, self.player == selected, self.allowed() else { return }
                self.refresh()
            }
            followUp = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.65, execute: work)
        }
    }
}
