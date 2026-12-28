import SwiftUI

struct QuickActionsPanel: View {
    @ObservedObject var actions: QuickActions
    var body: some View {
        if let link = actions.receivedLink {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("ui.mac.fromAndroid", fallback: "Link from Android")).font(.headline)
                Text(link).font(.caption).lineLimit(3).textSelection(.enabled)
                HStack {
                    Button(L10n.text("ui.mac.browser", fallback: "Open in browser"), action: actions.openLink)
                    Button(L10n.text("ui.dismiss", fallback: "Dismiss"), action: actions.dismissLink)
                }
            }
        }
        if let status = actions.status { Text(L10n.status(status)).font(.caption).foregroundStyle(.secondary) }
    }
}

struct MediaSettingsView: View {
    @ObservedObject var media: MediaController
    let mediaEnabled: Bool
    var body: some View {
        Section(L10n.text("ui.mac.media", fallback: "Media")) {
            Text(L10n.text("ui.mac.mediaEnable", fallback: "Enable Media controls above, choose a player and open it on your Mac."))
                .font(.caption).foregroundStyle(.secondary)
            Picker(L10n.text("ui.mac.player", fallback: "Player"), selection: $media.player) {
                ForEach(MediaPlayer.allCases) { Text($0 == .off ? L10n.text("ui.mac.off", fallback: "Off") : $0.title).tag($0) }
            }
            if media.player == .yandexMusic {
                if mediaEnabled {
                    YandexMusicAccessView(media: media)
                }
            } else if media.player != .off {
                Text(L10n.text("ui.mac.automation", fallback: "Allow Automation for the selected player when macOS asks."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if media.player.supportsCallPause {
                Toggle(L10n.text("ui.mac.pauseCalls", fallback: "Pause media during phone calls"), isOn: $media.pauseForCalls)
                Text(L10n.text("ui.mac.pauseDesc", fallback: "When a call rings or becomes active, playback pauses until you resume it."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !media.snapshot.detail.isEmpty && (media.player != .yandexMusic || YandexMusicAccess.current.granted) {
                Text(L10n.status(media.snapshot.detail)).font(.caption).foregroundStyle(.secondary)
            }
            Button(L10n.text("ui.mac.refresh", fallback: "Refresh player"), action: media.refresh)
        }
    }
}

private struct YandexMusicAccessView: View {
    @ObservedObject var media: MediaController
    @State private var granted = YandexMusicAccess.current.granted
    @State private var openFailed = false

    var body: some View {
        Text(L10n.text("ui.mac.yandex", fallback: "Keep the Yandex Music desktop window open. Android offers Previous, Play/Pause and Next. The center button always shows both symbols."))
            .font(.caption).foregroundStyle(.secondary)
        VStack(alignment: .leading, spacing: 6) {
            if granted {
                Label(L10n.text("ui.mac.yandexEnabled", fallback: "Yandex Music access enabled"), systemImage: "checkmark.circle")
            } else {
                Text(YandexMusicAccess.current.instructions).font(.caption).fixedSize(horizontal: false, vertical: true)
                Button(L10n.text("ui.mac.system", fallback: "Open System Settings…")) {
                    openFailed = !YandexMusicAccess.current.openSettings()
                }
                if openFailed {
                    Text(L10n.text("ui.mac.systemFailed", fallback: "Could not open System Settings. Open it from the Apple menu and follow the steps above."))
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
