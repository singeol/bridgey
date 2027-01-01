import AppKit
import SwiftUI

@main
struct BridgeyApp: App {
    @NSApplicationDelegateAdaptor(PhoneURLHandler.self) private var phoneURLHandler
    @StateObject private var discovery: BonjourDiscovery
    @StateObject private var pairing: PairingCoordinator
    @StateObject private var settings: BridgeySettings
    private let settingsWindow: SettingsWindowController
    private let callServiceProvider: CallServiceProvider

    init() {
        LegacyPreferences.migrateIfNeeded()
        let settings = BridgeySettings()
        _settings = StateObject(wrappedValue: settings)
        let identity = MacIdentity()
        let discovery = BonjourDiscovery(deviceName: settings.deviceName,
                                         publicKey: identity.publicKey)
        _discovery = StateObject(wrappedValue: discovery)
        let pairing = PairingCoordinator(deviceID: discovery.localDeviceID, deviceName: discovery.localDeviceName,
                                         settings: settings, identity: identity)
        pairing.observe(discovery)
        _pairing = StateObject(wrappedValue: pairing)
        let callServiceProvider = CallServiceProvider { [weak pairing] number in pairing?.sendCallWhenConnected(number) }
        self.callServiceProvider = callServiceProvider
        NSApplication.shared.servicesProvider = callServiceProvider
        settingsWindow = SettingsWindowController(discovery: discovery, pairing: pairing, settings: settings)
        phoneURLHandler.configure { [weak pairing] number in pairing?.sendCallWhenConnected(number) }
    }

    var body: some Scene {
        MenuBarExtra("Bridgey", systemImage: menuBarSymbol) {
            BridgeyPanel(
                discovery: discovery,
                pairing: pairing,
                settings: settings,
                onOpenSettings: settingsWindow.show
            )
            .environment(\.locale, L10n.locale)
            .id(settings.preferredLanguage)
        }
        .menuBarExtraStyle(.window)
    }

    private var menuBarSymbol: String {
        if pairing.isSharingScreen { return "airplayvideo" }
        if case .connected = pairing.state, !pairing.checkingLAN { return "link.circle.fill" }
        return "link.circle"
    }
}

private struct BridgeyPanel: View {
    @ObservedObject var discovery: BonjourDiscovery
    @ObservedObject var pairing: PairingCoordinator
    @ObservedObject var settings: BridgeySettings
    let onOpenSettings: () -> Void

    var body: some View {
        MenuBarPanelSurface {
            panelContent
        }
        .background(MenuBarWindowAnchor(onShow: pairing.checkLANConnection))
        .onAppear { pairing.refreshNotificationAuthorization() }
    }

    private var panelContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text("Bridgey").font(.headline)
                    Text(headerSubtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Circle()
                    .fill(isConnected ? Color.green : Color.secondary.opacity(0.45))
                    .frame(width: 8, height: 8)
            }

            if pairing.isSharingScreen {
                HStack {
                    Button(action: pairing.screen.prompt) {
                        Image(systemName: "airplayvideo").frame(width: 24, height: 24)
                            .accessibilityLabel(L10n.text("ui.mac_show_controls", fallback: "Show controls"))
                    }.help(L10n.text("ui.mac_show_controls", fallback: "Show controls"))
                    Spacer()
                    ChangeSharingButton(change: pairing.screen.changeSource)
                    StopSharingButton(stop: pairing.screen.stop)
                }
            }

            if !settings.hasCompletedOnboarding {
                welcomeCard
            } else {
                // Keep one stable row above the changing discovery/retry content.
                if pairing.canChooseRoute {
                    HStack {
                        InvitationPanel(pairing: pairing)
                        if pairing.invitation == nil {
                            Button("Bluetooth") { pairing.waitForBluetooth() }
                        }
                    }
                }
                switch pairing.state {
                case let .connected(_, name):
                    if pairing.checkingLAN {
                        statusCard(title: name, detail: checkingConnection, progress: true)
                    } else {
                        connectedCard(name: name)
                    }
                case let .connecting(name):
                    statusCard(title: L10n.format("ui.connecting_peer", fallback: "Connecting to %@…", name),
                               detail: pairing.waitingForLAN ? checkingConnection :
                                   L10n.text("ui.mac.secure", fallback: "Establishing a secure session…"),
                               progress: true)
                case let .verification(name, code): verificationCard(name: name, code: code)
                case let .failed(message): failureCard(message)
                case .idle:
                    if pairing.waitingBluetooth {
                        Text(L10n.text("ui.bt_wait", fallback: "Choose Bluetooth in Bridgey on Android within 90 seconds. Then compare the codes."))
                            .fixedSize(horizontal: false, vertical: true)
                        Button(L10n.text("ui.cancel", fallback: "Cancel")) { pairing.cancelBluetooth() }
                    } else if pairing.invitation == nil {
                        nearbyDevices
                    }
                }
            }

            if !pairing.fileTransfers.isEmpty {
                Divider()
                FileTransfersSummaryButton(count: pairing.fileTransfers.count) {
                    pairing.showFileTransferWindow()
                }
            }

            Divider()
            HStack {
                Button(action: onOpenSettings) {
                    Label(L10n.text("ui.settings", fallback: "Settings"), systemImage: "gearshape")
                }
                .buttonStyle(.plain)
                .help(Text(L10n.text("ui.settings", fallback: "Settings")))
                Spacer()
                Button(L10n.text("ui.mac.quit", fallback: "Quit Bridgey")) { NSApplication.shared.terminate(nil) }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
        }
        .padding(16)
    }

    private var isConnected: Bool {
        if case .connected = pairing.state { return !pairing.checkingLAN }
        return false
    }

    private var checkingConnection: String {
        L10n.text("ui.mac.checking", fallback: "Checking connection…")
    }

    private var headerSubtitle: String {
        if pairing.waitingBluetooth || pairing.usingBluetooth { return "Bluetooth" }
        if pairing.waitingForLAN { return L10n.text("ui.mac.search", fallback: "Looking for Android devices") }
        if pairing.checkingLAN { return "LAN" }
        if case .connecting = pairing.state {
            if pairing.using07 { return "LAN · 0.7" }
            return pairing.relayHost.map { "Relay · " + $0 } ?? "LAN"
        }
        if case .connected = pairing.state {
            if pairing.using07 { return "LAN · 0.7" }
            if let host = pairing.relayHost { return "Relay · " + host }
            return L10n.text("ui.connected", fallback: "Connected securely") + " · LAN"
        }
        return L10n.text("ui.mac.ready", fallback: "Ready on your local network")
    }

    @ViewBuilder
    private func connectedCard(name: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.gradient)
                    Image(systemName: "smartphone")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.white)
                }
                .frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.headline).lineLimit(1)
                    if pairing.isFeatureAvailable(.battery) {
                        if let battery = pairing.remoteBattery {
                            Label(
                                "\(battery.level)%\(battery.isCharging ? " · " + L10n.text("ui.charging", fallback: "Charging") : "")",
                                systemImage: battery.isCharging ? "battery.100percent.bolt" : batterySymbol(battery.level)
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        } else {
                            Text(L10n.text("ui.mac.wait", fallback: "Waiting for battery status…")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                Button { pairing.dismiss() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .disabled(pairing.fileTransferActive)
                    .help(L10n.text("ui.mac.disconnect", fallback: "Disconnect"))
            }

            if let call = pairing.remoteCall {
                VStack(alignment: .leading, spacing: 8) {
                    Label(L10n.callLabel(remoteCallStatusTitle(call.type)), systemImage: "phone.arrow.down.left.fill")
                        .font(.headline)
                        .foregroundStyle(Color.accentColor)
                    Text(call.caller.isEmpty ? call.applicationName : call.caller)
                        .font(.title3).fontWeight(.semibold).lineLimit(2)
                    if !call.detail.isEmpty && call.detail != call.caller {
                        Text(call.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if !call.actions.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(visibleCallActions(call.actions, limit: 3)) { action in
                                Button(L10n.callLabel(action.title)) { pairing.performRemoteCallAction(action) }
                                    .buttonStyle(.bordered)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    } else {
                        Text(L10n.text("ui.mac.usePhone", fallback: "Use the phone to control this call."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(12)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            ScreenButton(share: pairing.screen)
            LazyVGrid(columns: quickActionColumns, spacing: 8) {
                if pairing.isFeatureAvailable(.clipboard) {
                    actionButton(L10n.text("ui.clipboard", fallback: "Clipboard"), icon: "doc.on.clipboard") { pairing.sendClipboard() }
                }
                if pairing.isFeatureAvailable(.files) {
                    actionButton(L10n.text("ui.file", fallback: "File"), icon: "paperplane") { pairing.chooseAndSendFile() }
                }
                if pairing.isFeatureAvailable(.findDevice) {
                    actionButton(
                        pairing.macRinging || pairing.androidRinging ? L10n.text("ui.stop", fallback: "Stop") : L10n.text("ui.ring", fallback: "Ring"),
                        icon: pairing.macRinging || pairing.androidRinging ? "stop.circle" : "bell"
                    ) {
                        if pairing.macRinging || pairing.androidRinging { pairing.stopFinding() }
                        else { pairing.findAndroid() }
                    }
                }
                if pairing.isFeatureAvailable(.ping) {
                    actionButton(L10n.text("ui.ping", fallback: "Ping"), icon: "wave.3.right") { pairing.sendPing() }
                        .help(L10n.text("ui.mac.ring", fallback: "Play a short alert on Android"))
                }
                if pairing.isFeatureAvailable(.calls) {
                    actionButton(L10n.text("ui.call", fallback: "Call"), icon: "phone.arrow.up.right") { pairing.sendCallFromClipboard() }
                        .help(L10n.text("ui.mac.clipCall", fallback: "Call the phone number currently in the clipboard"))
                }
                if pairing.isFeatureAvailable(.links) {
                    actionButton(L10n.text("ui.link", fallback: "Link"), icon: "link") { pairing.quickActions.sendClipboardLink() }
                }
            }
            QuickActionsPanel(actions: pairing.quickActions)
            if pairing.isFeatureAvailable(.files) {
                Button { pairing.showFileDropWindow() } label: {
                    Label(
                        L10n.text("drop.open", fallback: "Open file drop window"),
                        systemImage: "rectangle.on.rectangle.angled"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        Color.accentColor.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4]))
                    )
                    .accessibilityHint(L10n.text("ui.mac.finder", fallback: "Opens a window that stays visible while you drag a file from Finder"))
            }
            if !pairing.isFeatureAvailable(.clipboard) &&
                !pairing.isFeatureAvailable(.files) &&
                !pairing.isFeatureAvailable(.findDevice) &&
                !pairing.isFeatureAvailable(.ping) &&
                !pairing.isFeatureAvailable(.links) &&
                !pairing.isFeatureAvailable(.calls) {
                Text(L10n.text("ui.actions_off", fallback: "Quick actions are turned off in Settings on one of your devices."))
                    .font(.caption).foregroundStyle(.secondary)
            }

            if let status = pairing.clipboardStatus {
                Label(L10n.status(status), systemImage: status == "Delivered" ? "checkmark.circle.fill" : "clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let status = pairing.callStatus {
                Label(L10n.status(status), systemImage: status == "Call started on Android" ? "phone.fill" : "phone.badge.clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let status = pairing.pingStatus {
                Label(L10n.status(status), systemImage: "wave.3.right")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if pairing.isFeatureAvailable(.notifications) && !pairing.notificationsAuthorized {
                Button { pairing.enableNotifications() } label: {
                    Label(
                        pairing.notificationPermissionDetermined ? L10n.text("ui.mac.alerts", fallback: "Open notification settings") : L10n.text("ui.mac.allow", fallback: "Enable Mac notifications"),
                        systemImage: "bell.badge"
                    )
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(Color.accentColor)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var welcomeCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(L10n.text("welcome.title", fallback: "Welcome to Bridgey"), systemImage: "link.circle.fill")
                .font(.headline)
            Text(L10n.text(
                "welcome.body",
                fallback: "Connect your phone and Mac to the same Wi-Fi. Select a nearby device, compare the code on both screens and confirm on the other device. Optional permissions are requested when you use a feature."
            ))
            .font(.caption)
            .foregroundStyle(.secondary)
            Button(L10n.text("welcome.continue", fallback: "Get started")) {
                settings.completeOnboarding()
            }
            .buttonStyle(.borderedProminent)
            .accessibilityHint(L10n.text("ui.mac.onboard", fallback: "Closes the welcome guide and starts device discovery"))
        }
        .padding(14)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func actionButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: icon).font(.system(size: 16, weight: .medium))
                Text(title).font(.caption2).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(.background.opacity(0.8), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityLabel(title)
        .accessibilityHint(L10n.format("ui.mac.action", fallback: "Runs the %@ action for the connected device", title))
    }

    @ViewBuilder
    private var nearbyDevices: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(L10n.text("ui.mac.near", fallback: "Nearby devices")).font(.subheadline.weight(.semibold))
            if discovery.peers.isEmpty {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.text("ui.mac.search", fallback: "Looking for Android devices"))
                        Text(L10n.text("ui.mac.network", fallback: "Keep both devices on the same Wi‑Fi network."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 8)
            } else {
                ForEach(discovery.peers) { peer in
                    Button {
                        pairing.selectNearby(peer)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "smartphone").frame(width: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(peer.deviceNameHint + (peer.protocolVersionHint == 2 ? " · 0.7" : "")).lineLimit(1)
                                Text(peer.deviceIDHint.map(pairing.trustedDeviceIDs.contains) == true ? L10n.text("ui.mac.reconnect", fallback: "Paired · click to reconnect") : L10n.text("ui.mac.pair", fallback: "Click to pair"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func statusCard(title: String, detail: String, progress: Bool) -> some View {
        HStack(spacing: 12) {
            if progress { ProgressView().controlSize(.small) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.medium)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
    }

    private func verificationCard(name: String, code: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.format("ui.mac.verify", fallback: "Verify %@", name)).font(.headline)
            Text(code).font(.system(size: 32, weight: .semibold, design: .monospaced))
            Text(pairing.awaitingPeerApproval
                ? L10n.text("ui.mac.wait_match", fallback: "Compare this code on your phone and confirm there.")
                : L10n.text("ui.mac.confirm", fallback: "Confirm only if the same code appears on both devices."))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if pairing.awaitingPeerApproval {
                    ProgressView().controlSize(.small)
                } else {
                    Button(L10n.text("ui.match", fallback: "Codes match")) { pairing.confirm(code: code) }
                        .buttonStyle(.borderedProminent)
                }
                Button(L10n.text("ui.cancel", fallback: "Cancel")) { pairing.cancel() }
            }
        }
        .padding(14).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
    }

    private func failureCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(L10n.text("ui.failed", fallback: "Couldn’t connect"), systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            Text(L10n.status(message)).font(.caption).foregroundStyle(.secondary)
            HStack {
                if message.contains("Local Network") {
                    Button(L10n.text("ui.mac.networkSettings", fallback: "Open Local Network Settings")) {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocalNetwork")!)
                    }
                }
                Button(L10n.text("ui.dismiss", fallback: "Dismiss")) { pairing.cancel() }
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
    }

    private func batterySymbol(_ level: Int) -> String {
        switch level {
        case 76...100: "battery.100percent"
        case 51...75: "battery.75percent"
        case 26...50: "battery.50percent"
        case 1...25: "battery.25percent"
        default: "battery.0percent"
        }
    }

    private var quickActionColumns: [GridItem] {
        [GridItem(.flexible(), spacing: 8), GridItem(.flexible())]
    }
}

@MainActor
private final class SettingsWindowController {
    private let discovery: BonjourDiscovery
    private let pairing: PairingCoordinator
    private let settings: BridgeySettings
    private var window: NSWindow?

    init(discovery: BonjourDiscovery, pairing: PairingCoordinator, settings: BridgeySettings) {
        self.discovery = discovery
        self.pairing = pairing
        self.settings = settings
    }

    func show() {
        if window == nil {
            let content = SettingsView(discovery: discovery, pairing: pairing, settings: settings)
                .onReceive(settings.$preferredLanguage) { [weak self] _ in
                    self?.window?.title = L10n.text("ui.mac.settings", fallback: "Bridgey Settings")
                }
            let created = NSWindow(contentViewController: NSHostingController(rootView: content))
            created.title = L10n.text("ui.mac.settings", fallback: "Bridgey Settings")
            created.styleMask = [.titled, .closable, .miniaturizable]
            created.setContentSize(NSSize(width: 600, height: 680))
            created.isReleasedWhenClosed = false
            created.setFrameAutosaveName("BridgeySettingsWindow")
            created.center()
            window = created
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

private struct SettingsView: View {
    @ObservedObject var discovery: BonjourDiscovery
    @ObservedObject var pairing: PairingCoordinator
    @ObservedObject var settings: BridgeySettings
    @State private var editedName = ""
    @State private var phoneLinkStatus: String?
    @State private var phoneLinkFailed = false
    @State private var page: SettingsDestination = .main
    @State private var search = ""

    var body: some View {
        VStack(spacing: 0) {
            if page != .main {
                HStack(spacing: 12) {
                    Button {
                        page = .main
                        search = ""
                    } label: {
                        Label(L10n.text("ui.settings_back", fallback: "Back"), systemImage: "chevron.left")
                    }
                    .keyboardShortcut("[", modifiers: .command)
                    Text(page.title).font(.headline)
                    Spacer()
                }.padding(.horizontal, 18).padding(.vertical, 12)
                if page == .notifications {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField(L10n.text("ui.search_apps", fallback: "Search apps"), text: $search)
                            .textFieldStyle(.plain)
                        if !search.isEmpty {
                            Button { search = "" } label: {
                                Image(systemName: "xmark.circle.fill")
                            }.buttonStyle(.plain).accessibilityLabel(L10n.text("ui.clearSearch", fallback: "Clear search"))
                        }
                    }
                    .padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    .padding(.horizontal, 18).padding(.bottom, 8)
                }
                Divider()
            }
            Form {
                switch page {
                case .main: general
                case .devices: devices
                case .notifications:
                    NotificationAppList(filters: pairing.notificationApps, query: search)
                    if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { history }
                }
            }
            .formStyle(.grouped)
            .id(page)
        }
        .environment(\.locale, L10n.locale)
        .padding(10)
        .frame(width: 560, height: 620)
        .onAppear {
            editedName = settings.deviceName
            pairing.refreshNotificationAuthorization()
            settings.refreshLoginItemStatus()
        }
    }

    private func destination(_ destination: SettingsDestination, symbol: String, count: Int? = nil) -> some View {
        Button { page = destination } label: {
            HStack {
                Label(destination.title, systemImage: symbol)
                Spacer()
                if let count { Text(String(count)).foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var devices: some View {
        Section(L10n.text("ui.paired", fallback: "Paired devices")) {
            if pairing.trustedDevices.isEmpty { Text(L10n.text("ui.no_paired", fallback: "No paired devices")).foregroundStyle(.secondary) }
            ForEach(pairing.trustedDevices) { device in
                DisclosureGroup(device.name) {
                    Text(L10n.text("ui.peer_hint", fallback: "Choose what this phone may use with this device."))
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(BridgeyFeature.allCases) { feature in
                        Toggle(isOn: Binding(
                            get: { settings.isEnabled(feature, for: device.id) },
                            set: {
                                settings.setForDevice(device.id, feature: feature, enabled: $0)
                                if feature == .remoteInput && $0 { requestAccessibilityIfUsable() }
                                if feature == .findDevice && !$0,
                                   case let .connected(connectedID, _) = pairing.state,
                                   connectedID == device.id { pairing.stopFinding() }
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(feature.title)
                                if connectedDeviceID == device.id && pairing.remoteFeatures[feature] == false {
                                    Text(L10n.format("ui.off_peer", fallback: "Off on %@", device.name)).font(.caption2).foregroundStyle(.orange)
                                }
                            }
                        }
                        .disabled(settings.globalFeatures[feature] == false)
                    }
                    RelaySetup(pairing: pairing, peer: device.id)
                    Button(L10n.text("ui.forget", fallback: "Forget device"), role: .destructive) { pairing.forget(deviceID: device.id) }
                }
            }
        }

    }

    @ViewBuilder private var history: some View {
        Section(L10n.text("ui.mac.history", fallback: "Notification history")) {
            Toggle(L10n.text("ui.mac.local", fallback: "Keep a private local history"), isOn: Binding(
                get: { settings.notificationHistoryEnabled },
                set: { settings.setNotificationHistoryEnabled($0) }
            ))
            Text(L10n.text("ui.mac.historyDesc", fallback: "Off by default. When enabled, Bridgey keeps at most 200 notifications for 7 days on this Mac. Turning it off deletes the history."))
                .font(.caption).foregroundStyle(.secondary)
            if settings.notificationHistoryEnabled {
                if pairing.notificationHistory.isEmpty {
                    Text(L10n.text("ui.mac.empty", fallback: "No forwarded notifications yet.")).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(pairing.notificationHistory.prefix(20))) { item in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(item.applicationName).font(.headline)
                                Spacer()
                                Text(item.receivedAt, format: .dateTime.day().month().hour().minute())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if !item.title.isEmpty { Text(item.title).fontWeight(.medium) }
                            if !item.text.isEmpty {
                                Text(item.text).lineLimit(3).foregroundStyle(.secondary)
                            }
                        }
                        .textSelection(.enabled)
                    }
                    Button(L10n.text("ui.mac.clear", fallback: "Clear history"), role: .destructive) { pairing.clearNotificationHistory() }
                }
            }
        }

    }

    @ViewBuilder private var general: some View {
        Section {
            Picker(selection: Binding(get: { settings.preferredLanguage }, set: settings.selectLanguage)) {
                Text(L10n.text("ui.language_system", fallback: "System default")).tag("")
                ForEach(L10n.languages, id: \.0) { tag, name in
                    Text(verbatim: name).tag(tag)
                }
            } label: {
                Label(L10n.text("ui.language_title", fallback: "Language"), systemImage: "globe")
            }
            destination(.notifications, symbol: "bell.badge")
            destination(.devices, symbol: "laptopcomputer.and.iphone", count: pairing.trustedDevices.count)
        }
        Section("Bridgey") {
            HStack {
                TextField(L10n.text("ui.device_name", fallback: "Device name"), text: $editedName)
                Button(L10n.text("ui.mac.save", fallback: "Save")) {
                    settings.setDeviceName(editedName)
                    pairing.updateDeviceName(settings.deviceName)
                }
                .disabled(editedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || editedName == settings.deviceName)
            }
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Development"
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            LabeledContent(L10n.text("ui.mac.version", fallback: "Version"), value: version + (build.map { " (\($0))" } ?? ""))
            UpdateCheck(installed: version)
            let policySection = L10n.policyLanguage
            if let policyURL = URL(string: "https://bridgey.ai/privacy/#\(policySection)") {
                Link(L10n.text("ui.privacy_policy", fallback: "Privacy policy"), destination: policyURL)
            }
            Toggle(L10n.text("ui.mac.autostart", fallback: "Launch at login"), isOn: Binding(
                get: { settings.launchAtLogin },
                set: { settings.setLaunchAtLogin($0) }
            ))
            if let message = settings.loginItemMessage { Text(message).font(.caption).foregroundStyle(.red) }
            HStack {
                LabeledContent(L10n.text("ui.received_files", fallback: "Received files"), value: settings.receiveFolderPath)
                Button(L10n.text("ui.mac.choose", fallback: "Choose") + "…") { settings.chooseReceiveFolder() }
            }
        }
        Section(L10n.text("ui.mac.features", fallback: "Features")) {
            Text(L10n.text("ui.mac.featuresDesc", fallback: "These switches control what this Mac shares with every paired device. Changes appear on a connected device immediately."))
                .font(.caption).foregroundStyle(.secondary)
            ForEach(BridgeyFeature.allCases) { feature in
                Toggle(feature.title, isOn: Binding(
                    get: { settings.globalFeatures[feature] != false },
                    set: {
                        settings.setGlobal(feature, enabled: $0)
                        if feature == .remoteInput && $0 { requestAccessibilityIfUsable() }
                        if feature == .findDevice && !$0 { pairing.stopFinding() }
                    }
                ))
            }
            if settings.globalFeatures[.notifications] != false && !pairing.notificationsAuthorized {
                Button(pairing.notificationPermissionDetermined ? L10n.text("ui.mac.alerts", fallback: "Open notification settings") : L10n.text("ui.mac.allow", fallback: "Enable Mac notifications")) {
                    pairing.enableNotifications()
                }
            }
        }
        RemoteControlSettingsView(host: pairing.remoteInput, audit: pairing.remoteInput.audit, settings: settings)
        Section(L10n.text("ui.mac.tel", fallback: "Phone links")) {
            Text(L10n.text("ui.mac.telDesc", fallback: "Make Bridgey handle tel: links from browsers and other Mac applications. The browser still asks before opening Bridgey."))
                .font(.caption).foregroundStyle(.secondary)
            Button(L10n.text("ui.mac.telAsk", fallback: "Use Bridgey for phone links")) { makeDefaultPhoneLinkHandler() }
            if let phoneLinkStatus {
                Text(phoneLinkStatus)
                    .font(.caption)
                    .foregroundStyle(phoneLinkFailed ? .red : .secondary)
            }
        }
        MediaSettingsView(media: pairing.mediaController, mediaEnabled: settings.isEnabled(.media, for: nil))
        ShortcutSettingsView(shortcuts: pairing.shortcuts)
        Section(L10n.text("ui.diagnostics", fallback: "Diagnostics")) {
            Text(L10n.text("ui.export_hint", fallback: "Export a bounded event log without clipboard text, notification content, file names, addresses, or device identifiers."))
                .font(.caption).foregroundStyle(.secondary)
            Button(L10n.text("ui.mac.diag", fallback: "Export Diagnostics…")) { pairing.exportDiagnostics() }
        }
        Text(L10n.text("ui.mac.privacy", fallback: "Bridgey communicates directly over your local network. Clipboard, files, and notification content are encrypted in transit."))
            .font(.caption).foregroundStyle(.secondary)

    }

    private var connectedDeviceID: String? {
        if case let .connected(deviceID, _) = pairing.state { return deviceID }
        return nil
    }

    private func requestAccessibilityIfUsable() {
        let grants = settings.deviceFeatures.compactMapValues { $0[.remoteInput] }
        guard remoteControlEffectivelyEnabled(globalEnabled: settings.globalFeatures[.remoteInput] == true, deviceGrants: grants) else { return }
        pairing.remoteInput.remoteControlEnabled()
    }


    private func makeDefaultPhoneLinkHandler() {
        let applicationURL = Bundle.main.bundleURL
        guard applicationURL.pathExtension == "app" else {
            phoneLinkFailed = true
            phoneLinkStatus = L10n.text("ui.bundleOnly", fallback: "Open the installed Bridgey app to handle phone links.")
            return
        }
        NSWorkspace.shared.setDefaultApplication(
            at: applicationURL,
            toOpenURLsWithScheme: "tel"
        ) { error in
            DispatchQueue.main.async {
                phoneLinkFailed = error != nil
                phoneLinkStatus = error.map { L10n.format("ui.registerFailed", fallback: "Could not register Bridgey. %@", $0.localizedDescription) }
                    ?? L10n.text("ui.mac.telDone", fallback: "Bridgey will now open phone links.")
            }
        }
    }
}
