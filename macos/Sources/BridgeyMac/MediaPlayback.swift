import Foundation

extension MediaPlayer {
    // These optional signals are hints only. Never use a notification's metadata
    // or sender to select a player or populate the phone's media panel.
    var playbackNotification: Notification.Name? {
        switch self {
        case .music: Notification.Name("com.apple.Music.playerInfo")
        case .spotify: Notification.Name("com.spotify.client.PlaybackStateChanged")
        default: nil
        }
    }

    var playbackScript: String? {
        guard supportsPlaybackState, let bundleID else { return nil }
        let duration = self == .spotify ? "(duration of current track) / 1000" : "duration of current track"
        return """
            try
                with timeout of 3 seconds
                    tell application id "\(bundleID)"
                        set sep to ASCII character 31
                        set playbackValue to player state as text
                        set loudnessLevel to sound volume
                        set t to ""
                        set a to ""
                        set d to 0
                        set p to 0
                        try
                            set t to name of current track
                            set a to artist of current track
                            set d to \(duration)
                            set p to player position
                        on error number errNum
                            if errNum is -1743 then return "\(PlaybackRead.denied)"
                        end try
                        if t is missing value then set t to ""
                        if a is missing value then set a to ""
                        if p is missing value then set p to 0
                        if d is missing value then set d to 0
                        if (count t) > 256 then set t to text 1 thru 256 of t
                        if (count a) > 256 then set a to text 1 thru 256 of a
                        return t & sep & a & sep & playbackValue & sep & (p as integer) & sep & (d as integer) & sep & loudnessLevel
                    end tell
                end timeout
            on error number errNum
                if errNum is -1743 then return "\(PlaybackRead.denied)"
                return ""
            end try
            """
    }
}

extension MediaSnapshot {
    func sameTrack(as other: MediaSnapshot) -> Bool {
        title == other.title && artist == other.artist && duration == other.duration
    }
}

// A missing sample is not an instruction to tear down Android's controls.
// Keep the previous display during a short retry window without refreshing
// its expiry. A persistent failure must still expire the controls.
struct PlaybackRead {
    static let denied = "bridgey:automation-denied" // errAEEventNotPermitted
    let snapshot: MediaSnapshot?
    let retryAfter: TimeInterval?

    init(output: String?, previous: MediaSnapshot, attempt: Int) {
        if output == Self.denied {
            snapshot = MediaSnapshot(detail: "Allow Bridgey in System Settings → Privacy & Security → Automation")
            retryAfter = nil
            return
        }
        let delays: [TimeInterval] = [0.35, 1, 2]
        let delay = delays.indices.contains(attempt) ? delays[attempt] : nil
        let fields = output?.components(separatedBy: "\u{1f}") ?? []
        guard fields.count == 6, !fields[2].isEmpty,
              let position = Int(fields[3]), let duration = Int(fields[4]), let volume = Int(fields[5]) else {
            snapshot = delay == nil ? MediaSnapshot(detail: "Refresh the selected player on your Mac") : nil
            retryAfter = delay
            return
        }
        let state = MediaSnapshot(title: String(fields[0].prefix(256)), artist: String(fields[1].prefix(256)),
                                  playing: fields[2] == "playing", position: min(max(position, 0), 604800),
                                  duration: min(max(duration, 0), 604800), volume: min(max(volume, 0), 100))
        // A player can temporarily lose track metadata during a seek or track change.
        let lostTitle = !previous.title.isEmpty && state.title.isEmpty
        let lostDuration = previous.duration > 0 && state.duration == 0 && state.title == previous.title
        if delay != nil && (lostTitle || lostDuration) {
            snapshot = nil
            retryAfter = delay
        } else {
            snapshot = state
            // At launch the transport can be ready before the first track.
            // Publish the buttons now and check again, without polling an idle player forever.
            let starting = !previous.detail.isEmpty || attempt > 0
            retryAfter = starting && state.title.isEmpty && state.duration == 0 ? delay : nil
        }
    }
}
