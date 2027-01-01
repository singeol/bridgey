import Foundation

enum L10n {
    static let preferenceKey = "settings.interfaceLanguage"
    static let languages = [
        ("en", "English"), ("ru", "Русский"), ("de", "Deutsch"), ("es", "Español"),
        ("fr", "Français"), ("pt-BR", "Português (Brasil)"), ("hi", "हिन्दी")
    ]
    static func supported(_ tag: String?) -> String {
        languages.first { $0.0 == tag }?.0 ?? ""
    }

    private static let catalogs: [String: Bundle] = {
        var result: [String: Bundle] = [:]
        for (tag, _) in languages {
            if let url = Bundle.main.url(forResource: tag, withExtension: "lproj"), let bundle = Bundle(url: url) {
                result[tag] = bundle
            }
        }
        return result
    }()

    static var language: String { supported(UserDefaults.standard.string(forKey: preferenceKey)) }
    static var locale: Locale { language.isEmpty ? .current : Locale(identifier: language) }
    static var policyLanguage: String {
        language.isEmpty ? Bundle.main.preferredLocalizations.first ?? "en" : language
    }

    static func text(_ key: String, fallback: String) -> String {
        NSLocalizedString(key, tableName: nil, bundle: catalogs[language] ?? .main, value: fallback, comment: "")
    }

    static func format(_ key: String, fallback: String, _ value: String) -> String {
        String(format: text(key, fallback: fallback), locale: locale, value)
    }

    static func callLabel(_ value: String) -> String {
        switch value {
        case "Incoming call": text("status.incoming", fallback: value)
        case "Call in progress": text("status.ongoing", fallback: value)
        case "Call screening": text("status.screening", fallback: value)
        case "Phone call": text("status.phoneCall", fallback: value)
        case "Answer": text("status.answer", fallback: value)
        case "Decline": text("status.decline", fallback: value)
        case "Hang Up": text("status.hangUp", fallback: value)
        default: value
        }
    }

    static func transferStatus(_ value: String, name: String) -> String {
        if value.hasPrefix("Sending " + name) {
            return L10n.format("status.fileSending", fallback: "Sending %@", String(value.dropFirst("Sending ".count)))
        }
        if value.hasPrefix("Receiving " + name) {
            return L10n.format("status.fileReceiving", fallback: "Receiving %@", String(value.dropFirst("Receiving ".count)))
        }
        if value == name + " saved on Android" {
            return L10n.format("status.fileSavedPhone", fallback: "%@ saved on Android", name)
        }
        if value == "Verifying " + name + " on Android…" {
            return L10n.format("status.fileVerifyPhone", fallback: "Verifying %@ on Android…", name)
        }
        let saved = "Saved " + name + " to "
        if value.hasPrefix(saved) {
            return L10n.format("status.fileSavedAt", fallback: "Saved in %@", String(value.dropFirst(saved.count)))
        }
        return status(value)
    }

    // These are protocol and coordinator status strings, never song or device names.
    static func status(_ value: String) -> String {
        switch value {
        case "Delivered":
            text("status.delivery", fallback: value)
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
        case "Sending link…":
            text("status.linkSending", fallback: value)
        case "Link received — open it below":
            text("status.linkReady", fallback: value)
        case "Could not start pairing listener":
            text("status.listen", fallback: value)
        case "Pairing connection lost":
            text("status.pairLost", fallback: value)
        case "Invalid pairing message":
            text("status.badPair", fallback: value)
        case "Local Network access is off. Enable Bridgey in System Settings → Privacy & Security → Local Network.":
            text("status.localOff", fallback: value)
        case "Copy a phone number first":
            text("status.copyPhone", fallback: value)
        case "Phone link does not contain a valid number":
            text("status.phoneLink", fallback: value)
        case "Android did not connect in time":
            text("status.phoneTimeout", fallback: value)
        case "Clipboard does not contain a valid phone number":
            text("status.badNumber", fallback: value)
        case "Android is not connected":
            text("status.androidOffline", fallback: value)
        case "Android did not confirm the call request":
            text("status.callTimeout", fallback: value)
        case "Confirm the call from the Android notification":
            text("status.confirmCall", fallback: value)
        case "Android rejected the call request":
            text("status.rejectCall", fallback: value)
        case "Encryption failed":
            text("status.cryptoFailed", fallback: value)
        case "Ping requires Bridgey 0.6 on both devices":
            text("status.pingUnsupported", fallback: value)
        case "Ping could not be encrypted":
            text("status.pingFailed", fallback: value)
        case "Android did not acknowledge the ping":
            text("status.pingTimeout", fallback: value)
        case "Waiting for Android…":
            text("status.waitingPhone", fallback: value)
        case "File transfer timed out":
            text("status.transferTimeout", fallback: value)
        case "Transfer cancelled":
            text("status.cancelTransfer", fallback: value)
        case "Reconnect before retrying":
            text("status.retryConnection", fallback: value)
        case "File transfer is turned off on one of your devices":
            text("status.fileOff", fallback: value)
        case "File transfer is turned off on Android":
            text("status.fileOffPhone", fallback: value)
        case "File verification failed":
            text("status.fileVerify", fallback: value)
        case "File transfer failed":
            text("status.fileFail", fallback: value)
        case "Transfer cancelled by Android":
            text("status.fileCancelPhone", fallback: value)
        case "File transfer interrupted":
            text("status.fileInterrupted", fallback: value)
        default:
            value
        }
    }
}
