import SwiftUI
import ApplicationServices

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
                Text("Yandex Music uses macOS Accessibility to read the player and operate its buttons and available sliders. Keep the desktop player window open.")
                    .font(.caption).foregroundStyle(.secondary)
                if mediaEnabled && !AXIsProcessTrusted() {
                    Button("Request Accessibility access") {
                        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
                    }
                    Text("Allow Bridgey under Privacy & Security → Accessibility, then refresh the player.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if media.player != .off {
                Text("Allow Automation for the selected player when macOS asks.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Pause media during phone calls", isOn: $media.pauseForCalls)
            Text("Pauses the selected player when a call rings or becomes active. Playback stays paused after the call; resume it when ready.")
                .font(.caption).foregroundStyle(.secondary)
            if !media.snapshot.detail.isEmpty { Text(media.snapshot.detail).font(.caption).foregroundStyle(.secondary) }
            Button("Refresh player", action: media.refresh)
        }
    }
}
