import SwiftUI

struct QuickActionsPanel: View {
    @ObservedObject var actions: QuickActions
    var body: some View {
        if let link = actions.receivedLink {
            VStack(alignment: .leading, spacing: 8) {
                Text("Link from Android").font(.headline)
                Text(link).font(.caption).lineLimit(3).textSelection(.enabled)
                HStack {
                    Button("Open in browser", action: actions.openLink)
                    Button("Dismiss", action: actions.dismissLink)
                }
            }
        }
        if let status = actions.status { Text(status).font(.caption).foregroundStyle(.secondary) }
    }
}

struct MediaSettingsView: View {
    @ObservedObject var media: MediaController
    let mediaEnabled: Bool
    var body: some View {
        Section("Media") {
            Text("Enable Media controls above, choose a player and open it on your Mac.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Player", selection: $media.player) {
                ForEach(MediaPlayer.allCases) { Text($0.title).tag($0) }
            }
            if media.player == .yandexMusic {
                if mediaEnabled {
                    YandexMusicAccessView(media: media)
                }
            } else if media.player != .off {
                Text("Allow Automation for the selected player when macOS asks.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if media.player.supportsCallPause {
                Toggle("Pause media during phone calls", isOn: $media.pauseForCalls)
                Text("When a call rings or becomes active, playback pauses until you resume it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !media.snapshot.detail.isEmpty && (media.player != .yandexMusic || YandexMusicAccess.current.granted) {
                Text(media.snapshot.detail).font(.caption).foregroundStyle(.secondary)
            }
            Button("Refresh player", action: media.refresh)
        }
    }
}

private struct YandexMusicAccessView: View {
    @ObservedObject var media: MediaController
    @State private var granted = YandexMusicAccess.current.granted
    @State private var openFailed = false

    var body: some View {
        Text("Keep the Yandex Music desktop window open. Android offers Previous, Play/Pause and Next. The center button always shows both symbols.")
            .font(.caption).foregroundStyle(.secondary)
        VStack(alignment: .leading, spacing: 6) {
            if granted {
                Label("Yandex Music access enabled", systemImage: "checkmark.circle")
            } else {
                Text(YandexMusicAccess.current.instructions).font(.caption).fixedSize(horizontal: false, vertical: true)
                Button("Open System Settings…") {
                    openFailed = !YandexMusicAccess.current.openSettings()
                }
                if openFailed {
                    Text("Could not open System Settings. Open it from the Apple menu and follow the steps above.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .onReceive(media.$snapshot) { _ in
            granted = YandexMusicAccess.current.granted
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            let allowed = YandexMusicAccess.current.granted
            if granted != allowed {
                granted = allowed
                media.refresh()
            }
        }
    }
}
