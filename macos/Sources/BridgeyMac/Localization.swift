import Foundation

enum L10n {
    static func text(_ key: String, fallback: String) -> String {
        NSLocalizedString(key, tableName: nil, bundle: .main, value: fallback, comment: "")
    }

    static func format(_ key: String, fallback: String, _ value: String) -> String {
        String(format: text(key, fallback: fallback), locale: Locale.current, value)
    }

    // These are protocol and coordinator status strings, never song or device names.
    static func status(_ value: String) -> String {
        switch value {
        case "Delivered":
            text("status.delivery", fallback: value)
        case "Ping delivered":
            text("status.ping_delivered", fallback: value)
        case "Sending…":
            text("status.media_sending", fallback: value)
        case "Clipboard is turned off on one of your devices":
            text("status.clipboard_off", fallback: value)
        case "Clipboard exceeds 32 KiB. Send large text or diagnostics as a file.":
            text("status.clipboard_big", fallback: value)
        case "No delivery acknowledgement":
            text("status.no_ack", fallback: value)
        case "Enable a player in Mac Settings → Media", "Select a player in Mac Settings → Media":
            text("status.choose_player", fallback: value)
        case "Copy a valid http or https link first":
            text("status.valid_url", fallback: value)
        case "No browser available", "Could not open your browser":
            text("status.no_browser", fallback: value)
        case "Not connected":
            text("status.not_connected", fallback: value)
        case "Connection lost":
            text("status.lost", fallback: value)
        case "This feature is turned off on one of your devices.", "Web links are unavailable on one of your devices":
            text("status.feature_off", fallback: value)
        case "Open Music on your Mac":
            text("status.open_music", fallback: value)
        case "Open Spotify on your Mac":
            text("status.open_spotify", fallback: value)
        case "Open Yandex Music on your Mac":
            text("status.open_yandex", fallback: value)
        case "Refresh the selected player on your Mac":
            text("status.refresh_player", fallback: value)
        case "Allow Bridgey in System Settings → Privacy & Security → Automation":
            text("status.allow_automation", fallback: value)
        case "Open the Yandex Music desktop player on your Mac and select a track":
            text("status.choose_yandex_track", fallback: value)
        case "Call started on Android":
            text("status.callStarted", fallback: value)
        case "Waiting for Android connection…":
            text("status.waitPhone", fallback: value)
        case "Sending call request…":
            text("status.calling", fallback: value)
        case "Clipboard is turned off on Android":
            text("status.copyOff", fallback: value)
        case "Clipboard is empty or unavailable":
            text("status.copyEmpty", fallback: value)
        case "Pinging Android…":
            text("status.pingAndroid", fallback: value)
        case "Sending link…":
            text("status.linkSending", fallback: value)
        case "Link received — open it below":
            text("status.linkReady", fallback: value)
        default:
            value
        }
    }
}
