import AppKit
import Combine
import CryptoKit
import Foundation
import Network
import Security
import Carbon
import UserNotifications
import UniformTypeIdentifiers

enum PairingState: Equatable {
    case idle
    case connecting(String)
    case verification(peerName: String, code: String)
    case connected(deviceID: String, peerName: String)
    case failed(String)

    func allowsRouteChoice(checkingLAN: Bool, bluetoothBusy: Bool, transferring: Bool) -> Bool {
        guard !bluetoothBusy, !transferring else { return false }
        switch self {
        case .idle, .connecting, .failed: return true
        case .connected: return checkingLAN
        case .verification: return false
        }
    }
}

struct RemoteBatteryStatus: Equatable {
    let level: Int
    let isCharging: Bool
}

struct RemoteCallAction: Identifiable, Equatable {
    let id: String
    let title: String
}

struct RemoteCallStatus: Equatable {
    let notificationID: String
    let deviceID: String
    let applicationName: String
    let caller: String
    let detail: String
    let type: String
    let actions: [RemoteCallAction]
}

struct FileTransferRow: Identifiable, Equatable {
    let id: String
    let name: String
    let status: String
    let active: Bool
    let startedAt: Date
    let retryable: Bool

    init(
        id: String,
        name: String,
        status: String,
        active: Bool,
        startedAt: Date = Date(),
        retryable: Bool = false
    ) {
        self.id = id
        self.name = name
        self.status = status
        self.active = active
        self.startedAt = startedAt
        self.retryable = retryable
    }
}

struct TrustedDeviceInfo: Identifiable, Equatable {
    let id: String
    let name: String
}

private struct BatteryPayload: Codable {
    let level: Int
    let isCharging: Bool
}

struct RemoteNotificationPayload: Codable {
    let packageName: String
    let applicationName: String
    let notificationId: String
    let title: String
    let text: String
    let timestamp: Int64
    let actions: [RemoteNotificationActionPayload]?
    let applicationIcon: String?
    let callType: String?
}

struct RemoteNotificationActionPayload: Codable {
    let actionToken: String
    let title: String
    let allowsReply: Bool
}

struct NotificationReferencePayload: Codable {
    let notificationId: String
}

struct NotificationActionCommandPayload: Codable {
    let notificationId: String
    let actionToken: String
    let replyText: String?
}

struct FileOfferPayload: Codable {
    let transferId: String
    let name: String
    let mimeType: String
    let size: Int64
    let sha256: String
}

struct FileCompletePayload: Codable {
    let transferId: String
    let sha256: String
}

struct FindDevicePayload: Codable {
    let alertId: String
}

struct PingPayload: Codable {
    let version: Int
}

struct CallRequestPayload: Codable {
    let number: String
}

struct FeatureStatePayload: Codable {
    let name: String
    let version: Int
    let features: [String: Bool]

    // Older phones mirrored live calls as regular notifications, even with controls off.
    var sharesCallStatus: Bool {
        version == 1 && features["call_status"] == true &&
            features["calls"] == true && features["notifications"] == true
    }

    var peerFeatures: [BridgeyFeature: Bool]? {
        guard version == 1, BridgeyFeature.allCases.filter(featureEnabledByLegacyPeer)
            .allSatisfy({ features[$0.rawValue] != nil }) else { return nil }
        return Dictionary(uniqueKeysWithValues: BridgeyFeature.allCases.map { ($0, features[$0.rawValue] ?? false) })
    }
}

// Bluetooth peers always send features.update. Never assume the LAN defaults on that route.
func defaultRemoteFeatureState(bluetooth: Bool = false) -> [BridgeyFeature: Bool] {
    Dictionary(uniqueKeysWithValues: BridgeyFeature.allCases.map { ($0, !bluetooth && featureEnabledByLegacyPeer($0)) })
}

private final class NotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    var onDismiss: ((String, String) -> Void)?
    var onAction: ((String, String, String, String?) -> Void)?

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        defer { completionHandler() }
        guard let notificationID = response.notification.request.content.userInfo["androidNotificationId"] as? String,
              let deviceID = response.notification.request.content.userInfo["androidDeviceId"] as? String else { return }
        if response.actionIdentifier == UNNotificationDismissActionIdentifier {
            onDismiss?(notificationID, deviceID)
        } else if response.actionIdentifier != UNNotificationDefaultActionIdentifier {
            let replyText = (response as? UNTextInputNotificationResponse)?.userText
            onAction?(notificationID, deviceID, response.actionIdentifier, replyText)
        }
    }
}

@MainActor
final class PairingCoordinator: ObservableObject {
    let screen = ScreenShare()
    @Published private(set) var isSharingScreen = false
    let remoteInput = RemoteInputHost.live()
    @Published private(set) var state: PairingState = .idle {
        didSet {
            if case .connected = state { return }
            remoteInput.connectionClosed()
            screen.bind(nil)
        }
    }
    @Published private(set) var trustedDeviceIDs: Set<String>
    @Published private(set) var clipboardStatus: String? = nil
    @Published private(set) var remoteBattery: RemoteBatteryStatus? = nil
    @Published private(set) var notificationsAuthorized = false
    @Published private(set) var notificationPermissionDetermined = false
    @Published private(set) var fileTransferStatus: String? = nil
    @Published private(set) var fileTransferActive = false {
        didSet {
            if fileTransferActive {
                stopLANProbe()
            } else if oldValue && (usingBluetooth || session?.relay != nil) {
                // Bonjour need not change again after the last file finishes or is cancelled.
                observeLANReturn(discoveredPeers, recheckRelay: session?.relay != nil)
            }
        }
    }
    @Published private(set) var fileTransfers: [String: FileTransferRow] = [:]
    @Published private(set) var macRinging = false
    @Published private(set) var androidRinging = false
    @Published private(set) var remoteFeatures = defaultRemoteFeatureState()
    @Published private(set) var notificationHistory: [NotificationHistoryItem] = []
    let notificationApps = NotificationAppFilters()
    @Published private(set) var remoteCall: RemoteCallStatus?
    @Published private(set) var callStatus: String?
    @Published private(set) var pingStatus: String?
    let quickActions = QuickActions()
    let mediaController = MediaController()
    let shortcuts = ShortcutSettings()

    var trustedDevices: [TrustedDeviceInfo] {
        trustRegistry.devices.map { device in
            TrustedDeviceInfo(id: device.id, name: device.name)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private let deviceID: String
    private var deviceName: String
    private let settings: BridgeySettings
    private let identity: MacIdentity
    private let trustRegistry: MacTrustRegistry
    private var listener: NWListener?
    private let bluetoothListener = BluetoothListener()
    private let incomingLANCheck = LANAvailabilityCheck()
    private let outgoingLANCheck = LANAvailabilityCheck()
    private var lanReturn = LANReturnTracker()
    @Published private(set) var waitingBluetooth = false
    var usingBluetooth: Bool { session?.bluetooth != nil }

    var canChooseRoute: Bool {
        state.allowsRouteChoice(checkingLAN: checkingLAN, bluetoothBusy: waitingBluetooth || usingBluetooth,
                                transferring: fileTransferActive)
    }

    // Re-check at click time. A reconnect may have succeeded since the panel
    // was drawn. Detach the old session before any late callback can run.
    private func takeOverConnectionAttempt() -> Bool {
        guard canChooseRoute, invitation == nil else { return false }
        reconnectWorkItem?.cancel()
        relayRetry?.cancel()
        relayDialer.stop()
        if session != nil || state != .idle { dismiss() }
        return true
    }

    func waitForBluetooth() {
        guard takeOverConnectionAttempt() else { return }
        waitingBluetooth = true
        bluetoothListener.start { [weak self] link in
            guard let self, self.waitingBluetooth else { link?.close(); return }
            self.waitingBluetooth = false
            guard let link else {
                self.state = .failed(L10n.text("ui.bt_failed", fallback: "Check Bluetooth access on both devices, then try again."))
                return
            }
            guard self.session == nil, self.state == .idle else { link.close(); return }
            self.state = .connecting("Bluetooth")
            let current = Session(bluetooth: link)
            self.scheduleConnectionTimeout(for: current)
            self.beginIncoming(current)
        }
    }

    func cancelBluetooth() {
        guard waitingBluetooth else { return }
        waitingBluetooth = false
        bluetoothListener.stop()
        resumeDiscovery()
    }

    @Published private(set) var invitation: LocalInvitation?

    func showInvitation() {
        guard let value = LocalInvitation(addresses: LocalInvitation.localAddresses()),
              takeOverConnectionAttempt() else { return }
        invitation = value
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
            if self?.invitation == value { self?.closeInvitation() }
        }
    }

    func closeInvitation() {
        guard invitation != nil else { return }
        invitation = nil
        // An offer already has a session ID before it presents the QR token.
        if session?.awaitingLANIntro == true { dismiss() }
        resumeDiscovery()
    }

    private func resumeDiscovery() {
        guard state == .idle, session == nil else { return }
        connectTrustedPeerIfNeeded(discoveredPeers)
        if session == nil { scheduleRelay() }
    }

    @Published private(set) var relay: RelayConfiguration?
    @Published private(set) var waitingRelayApproval = false
    @Published private(set) var relayStatus: String?
    private var pendingRelay: (config: RelayConfiguration, request: String)?
    private let relayDialer = RelayDialer()
    private var relayRetry: DispatchWorkItem?
    var using07: Bool { session?.legacy07 == true }
    var relayHost: String? { session?.relay?.host }
    var extendedRelayActive: Bool { session?.extendedRelay == true }

    private func finishOffer(failed: Bool) {
        pendingRelay = nil
        waitingRelayApproval = false
        relayStatus = failed ? L10n.text("ui.relay_failed", fallback: "Relay setup failed. Check both devices and try again.") : nil
    }

    func offerRelay(code: String, to peer: String) -> Bool {
        guard relay == nil, !usingBluetooth, !waitingRelayApproval, case .connected(let id, _) = state, id == peer,
              let current = session, current.relay == nil, current.remoteDeviceID == peer,
              let pinned = trustedIdentityKey(peer), pinned == current.remoteIdentityKey,
              let key = current.pairingKey, let config = RelayConfiguration(code: code, peer: peer),
              let encrypted = try? encrypt(config.invitation, key: key) else { return false }
        let request = UUID().uuidString.lowercased()
        pendingRelay = (config, request)
        waitingRelayApproval = true
        relayStatus = nil
        current.send(PairingMessage(kind: "relay.offer", sessionId: current.id, messageId: request,
                                    nonce: encrypted.nonce, ciphertext: encrypted.ciphertext))
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
            if self?.pendingRelay?.request == request { self?.finishOffer(failed: true) }
        }
        return true
    }

    private func receiveRelayResult(_ message: PairingMessage, in current: Session) {
        guard let pending = pendingRelay, current.relay == nil, case .connected(let peer, _) = state,
              pending.config.peer == peer, message.sessionId == current.id,
              message.messageId == pending.request, let key = current.pairingKey,
              let nonce = message.nonce, let cipher = message.ciphertext,
              let response = try? decrypt(nonce: nonce, ciphertext: cipher, key: key) else { return }
        switch RelaySetupResult(response: response, request: pending.request) {
        case .alreadyConfigured:
            finishOffer(failed: false)
            relayStatus = L10n.text("ui.relay_already_configured", fallback: "This phone already has a relay for this Mac. To replace it, remove the old relay in Bridgey settings on the phone and try again.")
        case .declined:
            finishOffer(failed: true)
        case .accepted:
            guard RelayStorage.save(pending.config) else { finishOffer(failed: true); return }
            finishOffer(failed: false)
            relay = pending.config
        }
    }

    func removeRelay() {
        relayRetry?.cancel()
        relayDialer.stop()
        if session?.relay != nil { dismiss() }
        guard RelayStorage.save(nil) else { finishOffer(failed: true); return }
        relay = nil
        finishOffer(failed: false)
    }

    private func scheduleRelay() {
        relayRetry?.cancel()
        guard !waitingBluetooth, invitation == nil, let config = relay, state == .idle, session == nil, trustedIdentityKey(config.peer) != nil else { return }
        let retry = DispatchWorkItem { [weak self] in
            guard let self, self.relay == config, self.state == .idle, self.session == nil else { return }
            guard self.invitation == nil, !self.waitingBluetooth else { return }
            self.relayDialer.wait(for: config) { [weak self] connection in
                guard let self, self.relay == config, self.state == .idle, self.session == nil,
                      self.invitation == nil, !self.waitingBluetooth,
                      self.trustedIdentityKey(config.peer) != nil else { connection.cancel(); return }
                self.beginOutgoing(connection, peerName: config.host, relay: config)
            }
            self.scheduleRelay()
        }
        relayRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: retry)
    }

    private var session: Session? {
        didSet {
            if oldValue !== session {
                screen.bind(nil)
                remoteInput.connectionClosed()
            }
            stopLANProbe()
            waitingForLAN = session?.initiatedLocally == true && session?.connection != nil && session?.relay == nil
            incomingLANCheck.stop()
            outgoingLANCheck.stop()
            if waitingRelayApproval { finishOffer(failed: true) }
            if session != nil {
                reconnectWorkItem?.cancel()
                if waitingBluetooth {
                    waitingBluetooth = false
                    bluetoothListener.stop()
                }
                relayRetry?.cancel()
                relayDialer.stop()
            }
        }
    }
    private var discoveredPeers: [DiscoveredPeer] = []
    private var discoveryCancellable: AnyCancellable?
    private var settingsCancellable: AnyCancellable?
    private var reconnectWorkItem: DispatchWorkItem?
    private var connectionTimeoutWorkItem: DispatchWorkItem?
    private var heartbeatWorkItem: DispatchWorkItem?
    private var lanProbe = LANResponseProbe()
    private var lanProbeWorkItem: DispatchWorkItem?
    @Published private(set) var checkingLAN = false
    @Published private(set) var waitingForLAN = false
    private var reconnectAttempt = 0
    private var callRequestID: String?
    private var callTimeoutWorkItem: DispatchWorkItem?
    private var callStatusClearWorkItem: DispatchWorkItem?
    private var pingRequestID: String?
    private var pingStatusClearWorkItem: DispatchWorkItem?
    private var pendingCallNumber: String?
    private var pendingCallExpiryWorkItem: DispatchWorkItem?
    private var remoteFeatureStateReceived = false
    private var clipboardSendID: String?
    private var clipboardTimeoutWorkItem: DispatchWorkItem?
    private let notificationPresenter = NotificationPresenter()
    private var remoteNotificationCategories: [String: UNNotificationCategory] = [:]
    private var incomingFiles: [String: IncomingFileTransfer] = [:]
    private var outgoingFiles: [String: OutgoingFileTransfer] = [:]
    private var outgoingFileSources: [String: URL] = [:]
    private var fileOperationID: UUID?
    private var filePreparationCancellation: FileCancellationToken?
    private var fileTransferWindow: FileTransferWindowController?
    private var fileDropWindow: FileDropWindowController?
    private lazy var callOverlayWindow = CallOverlayWindowController(pairing: self)
    private var activeRemoteCalls = ActiveRemoteCalls()
    private var hiddenCallOverlayIdentities = Set<String>()
    private var audibleCallIdentities = Set<String>()
    private var alertedNotificationIdentifiers = AlertedNotificationIdentifiers()
    private var cancelledTransferIDs = Set<String>()
    private var findDeviceSound: NSSound?
    private var lastSentBattery: LocalBatteryStatus?
    private let diagnostics = BridgeyDiagnostics()
    private let notificationHistoryStore: NotificationHistoryStore

    init(deviceID: String, deviceName: String, settings: BridgeySettings, identity: MacIdentity) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.settings = settings
        let notificationHistoryStore = NotificationHistoryStore()
        self.notificationHistoryStore = notificationHistoryStore
        if settings.notificationHistoryEnabled {
            notificationHistory = notificationHistoryStore.load()
        }
        self.identity = identity
        let trustRegistry = MacTrustRegistry()
        self.trustRegistry = trustRegistry
        Migration07().seed(trustRegistry.devices)
        trustedDeviceIDs = trustRegistry.deviceIDs
        screen.$phase.map { $0 == .sending }.removeDuplicates().assign(to: &$isSharingScreen)
        notificationPresenter.onDismiss = { [weak self] notificationID, deviceID in
            Task { @MainActor [weak self] in
                self?.dismissAndroidNotification(notificationID, deviceID: deviceID)
            }
        }
        notificationPresenter.onAction = { [weak self] notificationID, deviceID, actionToken, replyText in
            Task { @MainActor [weak self] in
                self?.performAndroidNotificationAction(
                    notificationID,
                    deviceID: deviceID,
                    actionToken: actionToken,
                    replyText: replyText
                )
            }
        }
        let remoteNotificationCategory = UNNotificationCategory(
            identifier: "bridgey.android.notification",
            actions: [],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        remoteNotificationCategories[remoteNotificationCategory.identifier] = remoteNotificationCategory
        UNUserNotificationCenter.current().setNotificationCategories(Set(remoteNotificationCategories.values))
        UNUserNotificationCenter.current().delegate = notificationPresenter
        refreshNotificationAuthorization()
        startListener()
        if let saved = RelayStorage.load(), trustedIdentityKey(saved.peer) != nil {
            relay = saved
            scheduleRelay()
        }
        quickActions.available = { [weak self] in self?.isFeatureAvailable($0) == true }
        quickActions.send = { [weak self] in self?.sendQuickPayload(kind: $0, payload: $1) == true }
        mediaController.allowed = { [weak self] in
            guard let self, case .connected = self.state else { return false }
            return self.isFeatureAvailable(.media)
        }
        mediaController.onState = { [weak self] in
            _ = self?.sendQuickPayload(kind: "media.state", payload: $0)
        }
        remoteInput.isAllowed = { [weak self] deviceID in
            guard let self, let current = self.session, case .connected = self.state,
                  current.relay == nil, current.bluetooth == nil, current.remoteDeviceID == deviceID, self.trustedDeviceIDs.contains(deviceID),
                  self.remoteFeatures[.remoteInput] == true else { return false }
            return self.isFeatureAvailable(.remoteInput)
        }
        remoteInput.revokeGrant = { [weak self] deviceID in
            self?.settings.setForDevice(deviceID, feature: .remoteInput, enabled: false)
        }
        remoteInput.send = { [weak self] deviceID, kind, payload in
            guard let self, self.session?.remoteDeviceID == deviceID else { return false }
            return self.sendQuickPayload(kind: kind, payload: payload)
        }
        shortcuts.perform = { [weak self] action in
            switch action {
            case .clipboard: self?.sendClipboard()
            case .call: self?.sendCallFromClipboard()
            case .link: self?.quickActions.sendClipboardLink()
            case .ping: self?.sendPing()
            }
        }
        shortcuts.register()
        settingsCancellable = Publishers.CombineLatest3(
            settings.$globalFeatures,
            settings.$deviceFeatures,
            settings.$notificationHistoryEnabled
        )
            .dropFirst()
            .sink { [weak self] value in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if !self.featureEnabled(.battery) { self.remoteBattery = nil }
                    if !self.featureEnabled(.ping) { self.clearPingStatus() }
                    if !self.featureEnabled(.findDevice) {
                        self.stopMacSound()
                        self.androidRinging = false
                    }
                    if !self.isFeatureAvailable(.links) { self.quickActions.reset() }
                    self.mediaController.reset()
                    if !self.featureEnabled(.clipboard) { self.clearClipboardSendStatus() }
                    if !self.canShowRemoteCalls { self.clearRemoteCall() }
                    if !self.featureEnabled(.calls) {
                        self.clearPendingCall()
                        self.clearCallStatus()
                    }
                    if value.2 {
                        self.notificationHistory = self.notificationHistoryStore.load()
                    } else {
                        self.clearNotificationHistory()
                    }
                    self.sendFeatureState()
                    self.mediaController.refresh()
                    self.remoteInput.policyChanged()
                    self.publishLocalBattery(force: true)
                }
            }
    }

    func refreshNotificationAuthorization() {
        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.getNotificationSettings { [weak self] settings in
            let authorized = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
            DispatchQueue.main.async {
                self?.notificationsAuthorized = authorized
                self?.notificationPermissionDetermined = settings.authorizationStatus != .notDetermined
            }
        }
    }

    func enableNotifications() {
        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.getNotificationSettings { [weak self] settings in
            guard let self else { return }
            if settings.authorizationStatus != .notDetermined {
                DispatchQueue.main.async { self.openNotificationSettings() }
                return
            }
            Task { @MainActor in self.requestNotificationAuthorization() }
        }
    }

    private func requestNotificationAuthorization() {
        let notificationCenter = UNUserNotificationCenter.current()
        notificationCenter.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, error in
            DispatchQueue.main.async {
                self?.notificationsAuthorized = granted
                self?.notificationPermissionDetermined = true
            }
            if error != nil {
                NSLog("PLUGIN notifications authorization failed")
            } else {
                NSLog("PLUGIN notifications authorization granted=%@", String(granted))
            }
        }
    }

    func openNotificationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    private weak var discovery: BonjourDiscovery?

    func observe(_ discovery: BonjourDiscovery) {
        self.discovery = discovery
        discovery.updateTrustedDevices(trustRegistry.devices)
        discoveryCancellable = discovery.$peers.sink { [weak self] peers in
            guard let self else { return }
            // Bonjour loss alone is inconclusive. Ask the live session first.
            if case let .connected(id, _) = self.state,
               self.discoveredPeers.contains(where: { $0.deviceIDHint == id }),
               !peers.contains(where: { $0.deviceIDHint == id }) {
                self.checkLANConnection()
            }
            self.discoveredPeers = peers
            // A phone can change its advertised host while an old dial is still waiting.
            // Never interrupt an established TCP connection or a user-selected route.
            if self.waitingForLAN, let attempt = self.session?.automaticLANPeer,
               !LANReconnect.matches(attempt, in: peers) {
                self.dismiss()
                self.reconnectAttempt = 0
                self.scheduleRelay()
            }
            self.observeLANReturn(peers)
            self.connectTrustedPeerIfNeeded(peers)
        }
    }

    // Let Android try first. If only Mac -> Android works, check the reverse
    // route once for the newly discovered, currently authenticated phone.
    private func observeLANReturn(_ peers: [DiscoveredPeer], recheckRelay: Bool = false) {
        let current = session
        let fallback = current?.bluetooth != nil || current?.relay != nil
        let id = fallback && current?.remoteConfirmed == true ? current?.remoteDeviceID : nil
        guard let peer = lanReturn.update(peers.filter { $0.protocolVersionHint == HybridHandshake.version }, fallbackPeer: id, recheckRelay: recheckRelay,
                                          transferring: fileTransferActive),
              let id, let host = peer.host, let current, case .connected = state, !fileTransferActive,
              let pinned = trustedIdentityKey(id), pinned == current.remoteIdentityKey,
              let alias = peer.alias, peer.pairingFingerprint == NearbySelection.hint(alias, id, pinned) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self, weak current] in
            guard let self, let current, self.session === current, self.lanReturn.contains(peer),
                  case .connected = self.state, self.trustedIdentityKey(id) == pinned else { return }
            if self.fileTransferActive {
                self.lanReturn.deferReturn(to: peer)
                return
            }
            let check = NWConnection(host: NWEndpoint.Host(host), port: 42_458, using: .tcp)
            self.outgoingLANCheck.start(check) { [weak self, weak current] in
                guard let current else { return }
                self?.returnToLAN(peer, from: current, pinned: pinned)
            }
        }
    }

    private func returnToLAN(_ peer: DiscoveredPeer, from current: Session, pinned: String) {
        guard session === current, case let .connected(id, name) = state,
              id == peer.deviceIDHint, let host = peer.host,
              lanReturn.contains(peer), trustedIdentityKey(id) == pinned else { return }
        if fileTransferActive {
            lanReturn.deferReturn(to: peer)
            return
        }
        diagnostics.record(category: current.relay == nil ? "bluetooth" : "relay", event: "lan_return", outcome: "reachable")
        cancel()
        reconnectWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state == .idle, self.session == nil, !self.waitingBluetooth,
                  self.invitation == nil, self.trustedIdentityKey(id) == pinned,
                  self.lanReturn.contains(peer) else { return }
            let connection = NWConnection(host: NWEndpoint.Host(host), port: 42_458, using: .tcp)
            self.beginOutgoing(connection, peerName: name, returningPeer: id)
        }
        reconnectWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    func selectNearby(_ peer: DiscoveredPeer) {
        if peer.protocolVersionHint == 2 {
            let alert = NSAlert()
            alert.messageText = peer.deviceNameHint + " · 0.7"
            alert.informativeText = L10n.text("ui.legacy_warning", fallback: "Use the original encrypted LAN connection without post-quantum protection for this session? Update both devices to use the new protocol.")
            alert.addButton(withTitle: L10n.text("ui.legacy_connect", fallback: "Connect once"))
            alert.addButton(withTitle: L10n.text("ui.cancel", fallback: "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        pair(peer, automatic: false, allow07: peer.protocolVersionHint == 2)
    }

    private func pair(_ peer: DiscoveredPeer, automatic: Bool, allow07: Bool = false) {
        guard invitation == nil, !waitingBluetooth, state == .idle, session == nil,
              let host = peer.host, peer.port == 42_458 else { return }
        let target = peer.deviceIDHint.flatMap { trustedDeviceIDs.contains($0) ? $0 : nil }
        if peer.protocolVersionHint == 2 {
            guard allow07, !automatic, peer.platformHint == "android",
                  let id = target, let pin = trustedIdentityKey(id), let alias = peer.alias,
                  Migration07().permits(id, pin), discovery?.peers.contains(peer) == true,
                  NearbySelection.hint(alias, id, pin) == peer.pairingFingerprint else { return }
        } else if peer.protocolVersionHint != HybridHandshake.version || allow07 { return }
        guard !automatic || target != nil else { return }
        diagnostics.record(category: "pairing", event: "connection_started")
        NSLog("PAIRING started")
        let connection = NWConnection(host: NWEndpoint.Host(host), port: 42_458, using: .tcp)
        beginOutgoing(connection, peerName: peer.deviceNameHint, returningPeer: target,
                      selection: automatic ? nil : NearbySelection(tap: peer, trusted: trustedDeviceIDs),
                      automaticPeer: automatic ? peer : nil, legacy07: allow07)
        guard target != nil, let current = session else { return }
        current.addressRetry = peer
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self, weak current] in
            guard let self, let current else { return }
            _ = self.retryLocalAddress(current)
        }
    }

    // Only switch before TCP is ready. The replacement session must still
    // authenticate the same paired phone. Never replay a handshake or command.
    private func retryLocalAddress(_ current: Session) -> Bool {
        guard session === current, waitingForLAN, let peer = current.addressRetry,
              let id = current.returningPeer, trustedIdentityKey(id) != nil,
              let host = discovery?.localAddress(for: peer) else { return false }
        diagnostics.record(category: "transport", event: "lan_ipv4_retry")
        let connection = NWConnection(host: NWEndpoint.Host(host), port: 42_458, using: .tcp)
        beginOutgoing(connection, peerName: peer.deviceNameHint, returningPeer: id,
                      automaticPeer: current.automaticLANPeer, legacy07: current.legacy07)
        return true
    }

    private func beginOutgoing(_ connection: NWConnection, peerName: String, relay: RelayConfiguration? = nil,
                               returningPeer: String? = nil, selection: NearbySelection? = nil,
                               automaticPeer: DiscoveredPeer? = nil, legacy07: Bool = false) {
        state = .connecting(peerName)
        let current = Session(connection: connection, peerName: peerName, relay: relay)
        current.returningPeer = returningPeer
        current.automaticLANPeer = automaticPeer
        current.legacy07 = legacy07
        current.selection = selection
        current.initiatedLocally = true
        current.id = UUID().uuidString.lowercased()
        session?.close()
        session = current
        remoteBattery = nil
        clearPingStatus()
        quickActions.reset()
        mediaController.reset()
        lastSentBattery = nil
        remoteFeatures = defaultRemoteFeatureState()
        remoteFeatureStateReceived = false
        clearRemoteCall()
        scheduleConnectionTimeout(for: current)
        configure(current) { [weak current] in
            guard let current else { return }
            do { try current.sendOffer() } catch { current.onFailure?() }
        }
    }

    var awaitingPeerApproval: Bool { session?.selection != nil }

    func confirm(code: String) {
        guard let current = session, case .verification = state, current.code == code,
              current.selection == nil, !current.localConfirmed, current.pairingKey != nil else { return }
        confirm(current)
    }

    private func confirm(_ current: Session) {
        current.localConfirmed = true
        let identityKey = identity.publicKey
        current.send(PairingMessage(
            kind: "pairing.confirm",
            sessionId: current.id,
            deviceId: deviceID,
            identityKey: identityKey,
            proof: confirmationProof(
                key: current.pairingKey!,
                sessionID: current.id,
                deviceID: deviceID,
                identityKey: identityKey
            ),
            signature: identity.sign(authTranscript(current))
        ))
        completeIfConfirmed(current)
    }

    func cancel() {
        connectionTimeoutWorkItem?.cancel()
        heartbeatWorkItem?.cancel()
        let current = session
        session = nil
        current?.send(PairingMessage(kind: "pairing.cancel", sessionId: current?.id ?? ""))
        current?.close()
        if fileTransferActive { cancelIncomingFiles() }
        stopMacSound()
        androidRinging = false
        clearRemoteCall()
        clearPendingCall()
        clearCallStatus()
        clearClipboardSendStatus()
        clearPingStatus()
        quickActions.reset()
        mediaController.reset()
        lastSentBattery = nil
        remoteFeatures = defaultRemoteFeatureState()
        remoteFeatureStateReceived = false
        state = .idle
        scheduleRelay()
    }

    func dismiss() {
        connectionTimeoutWorkItem?.cancel()
        heartbeatWorkItem?.cancel()
        let current = session
        session = nil
        current?.close()
        if fileTransferActive { cancelIncomingFiles() }
        stopMacSound()
        androidRinging = false
        remoteBattery = nil
        clearRemoteCall()
        clearPendingCall()
        clearCallStatus()
        clearClipboardSendStatus()
        clearPingStatus()
        quickActions.reset()
        mediaController.reset()
        lastSentBattery = nil
        remoteFeatures = defaultRemoteFeatureState()
        remoteFeatureStateReceived = false
        state = .idle
    }

    func forget(deviceID: String) {
        if relay?.peer == deviceID { removeRelay() }
        Migration07().retire(deviceID)
        trustRegistry.remove(deviceID: deviceID)
        trustedDeviceIDs.remove(deviceID)
        discovery?.updateTrustedDevices(trustRegistry.devices)
        settings.removeDevice(deviceID)
        if session?.returningPeer == deviceID { dismiss() }
        if case let .connected(connectedID, _) = state, connectedID == deviceID { dismiss() }
        NSLog("PAIRING revoked")
    }

    func updateDeviceName(_ value: String) {
        deviceName = String(value.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
    }

    func sendCallFromClipboard() {
        guard let value = NSPasteboard.general.string(forType: .string) else {
            setTransientCallStatus("Copy a phone number first")
            return
        }
        sendCall(value)
    }

    func sendCallWhenConnected(_ value: String) {
        guard let number = normalizedPhoneNumber(value) else {
            setTransientCallStatus("Phone link does not contain a valid number")
            return
        }
        pendingCallNumber = number
        pendingCallExpiryWorkItem?.cancel()
        if flushPendingCallIfPossible() { return }
        callStatusClearWorkItem?.cancel()
        callStatusClearWorkItem = nil
        callStatus = "Waiting for Android connection…"
        let expiry = DispatchWorkItem { [weak self] in
            guard let self, self.pendingCallNumber == number else { return }
            self.pendingCallNumber = nil
            self.pendingCallExpiryWorkItem = nil
            self.setTransientCallStatus("Android did not connect in time")
        }
        pendingCallExpiryWorkItem = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: expiry)
    }

    func sendCall(_ value: String) {
        callStatusClearWorkItem?.cancel()
        callStatusClearWorkItem = nil
        guard isFeatureAvailable(.calls) else {
            setTransientCallStatus("This feature is turned off on one of your devices.")
            return
        }
        guard let number = normalizedPhoneNumber(value) else {
            setTransientCallStatus("Clipboard does not contain a valid phone number")
            return
        }
        guard let current = session, case .connected = state,
              let plaintext = try? JSONEncoder().encode(CallRequestPayload(number: number)),
              let encrypted = try? encrypt(plaintext, key: current.pairingKey!) else {
            setTransientCallStatus("Android is not connected")
            return
        }
        let messageID = UUID().uuidString.lowercased()
        callRequestID = messageID
        callStatus = "Sending call request…"
        current.send(PairingMessage(
            kind: "calls.request",
            sessionId: current.id,
            messageId: messageID,
            nonce: encrypted.nonce,
            ciphertext: encrypted.ciphertext
        ))
        callTimeoutWorkItem?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard self?.callRequestID == messageID else { return }
            self?.callRequestID = nil
            self?.setTransientCallStatus("Android did not confirm the call request")
        }
        callTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: timeout)
    }

    private func clearCallStatus() {
        callTimeoutWorkItem?.cancel()
        callTimeoutWorkItem = nil
        callStatusClearWorkItem?.cancel()
        callStatusClearWorkItem = nil
        callRequestID = nil
        callStatus = nil
    }

    @discardableResult
    private func flushPendingCallIfPossible() -> Bool {
        let isConnected: Bool
        if case .connected = state { isConnected = true } else { isConnected = false }
        guard let number = pendingCallNumber,
              pendingPhoneCallCanDispatch(
                isConnected: isConnected,
                featureStateReceived: remoteFeatureStateReceived
              ) else { return false }
        pendingCallNumber = nil
        pendingCallExpiryWorkItem?.cancel()
        pendingCallExpiryWorkItem = nil
        sendCall(number)
        return true
    }

    private func clearPendingCall() {
        pendingCallNumber = nil
        pendingCallExpiryWorkItem?.cancel()
        pendingCallExpiryWorkItem = nil
    }

    private func setTransientCallStatus(_ status: String) {
        callStatusClearWorkItem?.cancel()
        callStatus = status
        let work = DispatchWorkItem { [weak self] in
            self?.callStatus = nil
            self?.callStatusClearWorkItem = nil
        }
        callStatusClearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    private func featureEnabled(_ feature: BridgeyFeature, current: Session? = nil) -> Bool {
        if (current ?? session)?.legacy07 == true && feature == .remoteInput { return false }
        if (current ?? session)?.bluetooth != nil && !BluetoothListener.features.contains(feature) { return false }
        if let route = current ?? session, route.relay != nil && !route.allowsRelayFeature(feature) { return false }
        let id = (current ?? session)?.remoteDeviceID
        return settings.isEnabled(feature, for: id?.isEmpty == false ? id : nil)
    }

    func isFeatureAvailable(_ feature: BridgeyFeature) -> Bool {
        effectiveFeatureAvailable(
            localEnabled: featureEnabled(feature),
            remoteEnabled: remoteFeatures[feature] != false
        )
    }

    func sendClipboard() {
        guard let current = session, case .connected = state else { return }
        guard isFeatureAvailable(.clipboard) else {
            clipboardStatus = "Clipboard is turned off on one of your devices"
            return
        }
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
            clipboardStatus = "Clipboard is empty or unavailable"
            return
        }
        guard clipboardTextFits(text) else {
            clipboardStatus = "Clipboard exceeds 32 KiB. Send large text or diagnostics as a file."
            return
        }
        let html = NSPasteboard.general.data(forType: .html)
            .flatMap { String(data: $0, encoding: .utf8) }
        let richContent = RichClipboardContent(text: text, html: html)
        let plaintext = richContent.flatMap { try? JSONEncoder().encode($0) } ?? Data(text.utf8)
        guard let encrypted = try? encrypt(plaintext, key: current.pairingKey!) else {
            clipboardStatus = "Encryption failed"
            return
        }
        let messageID = UUID().uuidString.lowercased()
        current.send(PairingMessage(
            kind: richContent == nil ? "clipboard.update" : "clipboard.rich",
            sessionId: current.id,
            messageId: messageID,
            nonce: encrypted.nonce,
            ciphertext: encrypted.ciphertext
        ))
        clipboardTimeoutWorkItem?.cancel()
        clipboardSendID = messageID
        clipboardStatus = "Sending…"
        let timeout = DispatchWorkItem { [weak self, weak current] in
            guard let self, let current, self.session === current,
                  self.clipboardSendID == messageID else { return }
            self.clipboardSendID = nil
            self.clipboardTimeoutWorkItem = nil
            self.clipboardStatus = "No delivery acknowledgement"
            self.sendFeatureState()
        }
        clipboardTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: timeout)
        NSLog("PLUGIN clipboard sent")
    }

    private func clearClipboardSendStatus() {
        clipboardTimeoutWorkItem?.cancel()
        clipboardTimeoutWorkItem = nil
        clipboardSendID = nil
        clipboardStatus = nil
    }

    func sendPing() {
        guard let current = session, case .connected = state else {
            setTransientPingStatus("Android is not connected")
            return
        }
        guard isFeatureAvailable(.ping) else {
            setTransientPingStatus("Ping requires Bridgey 0.6 on both devices")
            return
        }
        guard let plaintext = try? JSONEncoder().encode(PingPayload(version: 1)),
              let encrypted = try? encrypt(plaintext, key: current.pairingKey!) else {
            setTransientPingStatus("Ping could not be encrypted")
            return
        }
        let messageID = UUID().uuidString.lowercased()
        clearPingStatus()
        pingRequestID = messageID
        current.send(PairingMessage(
            kind: "ping.request",
            sessionId: current.id,
            messageId: messageID,
            nonce: encrypted.nonce,
            ciphertext: encrypted.ciphertext
        ))
        // An incoming ping can display its own status while we wait for this ack.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard self?.pingRequestID == messageID else { return }
            self?.pingRequestID = nil
            self?.setTransientPingStatus("Android did not acknowledge the ping")
        }
    }

    private func receivePing(_ message: PairingMessage, in current: Session) throws {
        guard featureEnabled(.ping, current: current) else {
            sendFeatureState()
            return
        }
        guard case .connected = state,
              message.sessionId == current.id,
              let messageID = message.messageId,
              current.acceptMessageID(messageID),
              let nonce = message.nonce,
              let ciphertext = message.ciphertext,
              let plaintext = try? decrypt(nonce: nonce, ciphertext: ciphertext, key: current.pairingKey!),
              let payload = try? JSONDecoder().decode(PingPayload.self, from: plaintext),
              payload.version == 1 else { throw PairingError.invalidMessage }
        NSSound(named: NSSound.Name("Glass"))?.play()
        setTransientPingStatus(L10n.format("status.gotPing", fallback: "Ping from %@", current.peerName))
        current.send(PairingMessage(kind: "ping.ack", sessionId: current.id, messageId: messageID))
        NSLog("PLUGIN ping received")
    }

    private func setTransientPingStatus(_ value: String) {
        pingStatusClearWorkItem?.cancel()
        pingStatus = value
        let work = DispatchWorkItem { [weak self] in
            self?.pingStatus = nil
            self?.pingStatusClearWorkItem = nil
        }
        pingStatusClearWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }

    private func clearPingStatus() {
        pingRequestID = nil
        pingStatusClearWorkItem?.cancel()
        pingStatusClearWorkItem = nil
        pingStatus = nil
    }

    private func sendQuickPayload(kind: String, payload: [String: Any]) -> Bool {
        guard let current = session, case .connected = state, let key = current.pairingKey,
              let data = try? JSONSerialization.data(withJSONObject: payload), data.count <= 32768,
              let encrypted = try? encrypt(data, key: key) else { return false }
        current.send(PairingMessage(kind: kind, sessionId: current.id,
            messageId: UUID().uuidString.lowercased(), nonce: encrypted.nonce, ciphertext: encrypted.ciphertext))
        return true
    }

    private func receiveQuickPayload(_ message: PairingMessage, current: Session) {
        guard session === current, case .connected = state, message.sessionId == current.id,
              let key = current.pairingKey, let id = message.messageId, current.acceptMessageID(id),
              let nonce = message.nonce, let ciphertext = message.ciphertext,
              let data = try? decrypt(nonce: nonce, ciphertext: ciphertext, key: key), data.count <= 8192,
              let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              payload["version"] as? Int == 1 else { return }
        if message.kind == "quick.request" {
            guard let feature = payload["feature"] as? String, let sequence = payload["sequence"] as? Int,
                  current.quickSequence.accept(feature: feature, sequence: sequence) else { return }
        }
        if message.kind == "quick.request", payload["feature"] as? String == "media" {
            guard let requestID = payload["requestId"] as? String, UUID(uuidString: requestID) != nil else { return }
            let reply: (Bool) -> Void = { [weak self, weak current] accepted in
                guard let self, let current, self.session === current else { return }
                _ = self.sendQuickPayload(kind: "quick.result", payload: [
                    "version": 1, "requestId": requestID, "feature": "media", "accepted": accepted
                ])
            }
            guard isFeatureAvailable(.media), mediaController.player.accepts(expectedPlayer: payload["expectedPlayer"]),
                  let action = payload["action"] as? String,
                  let value = payload["value"] as? String else { reply(false); return }
            mediaController.command(action: action, value: value, completion: reply)
        } else {
            quickActions.receive(message.kind, payload: payload)
        }
    }

    private func receiveRemoteInput(_ message: PairingMessage, in current: Session) {
        guard !current.legacy07 else { return }
        guard current.relay == nil, current.bluetooth == nil, session === current, case .connected = state, message.sessionId == current.id,
              RemoteInputMessage.kinds.contains(message.kind),
              let key = current.pairingKey, let nonce = message.nonce, nonce.utf8.count == 16,
              let ciphertext = message.ciphertext, ciphertext.utf8.count <= RemoteInputLimits.maximumCiphertextLength,
              let data = try? decrypt(nonce: nonce, ciphertext: ciphertext, key: key) else { return }
        remoteInput.receive(kind: message.kind, payload: data, deviceID: current.remoteDeviceID, deviceName: current.peerName)
    }


    private func publishLocalBattery(force: Bool = false) {
        guard isFeatureAvailable(.battery),
              let current = session, case .connected = state,
              let status = currentMacBatteryStatus(),
              force || status != lastSentBattery,
              let plaintext = try? JSONEncoder().encode(BatteryPayload(
                level: status.level,
                isCharging: status.isCharging
              )),
              let encrypted = try? encrypt(plaintext, key: current.pairingKey!) else { return }
        lastSentBattery = status
        current.send(PairingMessage(
            kind: "battery.update",
            sessionId: current.id,
            messageId: UUID().uuidString.lowercased(),
            nonce: encrypted.nonce,
            ciphertext: encrypted.ciphertext
        ))
        NSLog("PLUGIN battery sent")
    }

    func findAndroid() {
        _ = sendFindCommand(kind: "find.start")
    }

    func stopFinding() {
        stopMacSound()
        _ = sendFindCommand(kind: "find.stop")
    }

    private func sendFindCommand(kind: String) -> Bool {
        guard let current = session, case .connected = state,
              // A final stop may follow a local opt-out, but build 51 cannot parse it on Bluetooth.
              (current.bluetooth == nil && current.relay == nil) || remoteFeatures[.findDevice] == true,
              (kind != "find.start" || isFeatureAvailable(.findDevice)),
              let payload = try? JSONEncoder().encode(FindDevicePayload(alertId: "active")),
              let encrypted = try? encrypt(payload, key: current.pairingKey!) else { return false }
        current.send(PairingMessage(
            kind: kind,
            sessionId: current.id,
            messageId: UUID().uuidString.lowercased(),
            nonce: encrypted.nonce,
            ciphertext: encrypted.ciphertext
        ))
        return true
    }

    private func receiveFindCommand(_ message: PairingMessage, in current: Session, start: Bool) throws {
        if start && !isFeatureAvailable(.findDevice) { return }
        guard case .connected = state,
              message.sessionId == current.id,
              let messageID = message.messageId,
              current.acceptMessageID(messageID),
              let nonce = message.nonce,
              let ciphertext = message.ciphertext,
              let plaintext = try? decrypt(nonce: nonce, ciphertext: ciphertext, key: current.pairingKey!),
              let payload = try? JSONDecoder().decode(FindDevicePayload.self, from: plaintext),
              payload.alertId == "active" else { throw PairingError.invalidMessage }
        if start {
            startMacSound()
            _ = sendFindCommand(kind: macRinging ? "find.started" : "find.stopped")
        } else {
            stopMacSound()
            androidRinging = false
            _ = sendFindCommand(kind: "find.stopped")
        }
        NSLog("PLUGIN find-device %@", start ? "started" : "stopped")
    }

    private func receiveFindAcknowledgement(
        _ message: PairingMessage,
        in current: Session,
        started: Bool
    ) throws {
        guard case .connected = state,
              message.sessionId == current.id,
              let messageID = message.messageId,
              current.acceptMessageID(messageID),
              let nonce = message.nonce,
              let ciphertext = message.ciphertext,
              let plaintext = try? decrypt(nonce: nonce, ciphertext: ciphertext, key: current.pairingKey!),
              let payload = try? JSONDecoder().decode(FindDevicePayload.self, from: plaintext),
              payload.alertId == "active" else { throw PairingError.invalidMessage }
        androidRinging = started && isFeatureAvailable(.findDevice)
    }

    private func startMacSound() {
        guard !macRinging else { return }
        guard let sound = NSSound(contentsOfFile: "/System/Library/Sounds/Funk.aiff", byReference: true) else { return }
        sound.loops = true
        findDeviceSound = sound
        macRinging = true
        sound.play()
    }

    private func stopMacSound() {
        findDeviceSound?.stop()
        findDeviceSound = nil
        macRinging = false
    }

    func chooseAndSendFile() {
        guard session != nil, case .connected = state else {
            fileTransferStatus = "Not connected — file was not sent"
            return
        }
        guard isFeatureAvailable(.files) else {
            fileTransferStatus = "File transfer is turned off on one of your devices"
            return
        }
        // MenuBarExtra closes its transient window after invoking the action.
        // Present the picker on the next run-loop turn as an app-modal panel so
        // an LSUIElement app can reliably bring it in front of other windows.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            NSApp.activate(ignoringOtherApps: true)
            let panel = NSOpenPanel()
            panel.title = L10n.text("ui.sendToAndroid", fallback: "Send file to Android")
            panel.prompt = "Send"
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.level = .floating
            guard panel.runModal() == .OK, let url = panel.url else { return }
            self.prepareFile(url)
        }
    }

    @discardableResult
    func sendDroppedFile(_ url: URL) -> Bool {
        guard session != nil, case .connected = state else {
            fileTransferStatus = "Not connected — file was not sent"
            return false
        }
        guard isFeatureAvailable(.files) else {
            fileTransferStatus = "File transfer is turned off on one of your devices"
            return false
        }
        guard url.isFileURL,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            fileTransferStatus = "Drop a file, not a folder"
            return false
        }
        prepareFile(url)
        return true
    }

    func exportDiagnostics() {
        let stateName: String
        switch state {
        case .idle: stateName = "idle"
        case .connecting: stateName = "connecting"
        case .verification: stateName = "verification"
        case .connected: stateName = "connected"
        case .failed: stateName = "failed"
        }
        let localFeatures = Dictionary(uniqueKeysWithValues: BridgeyFeature.allCases.map {
            ($0, settings.isEnabled($0, for: nil))
        })
        guard let report = try? diagnostics.report(
            connectionState: stateName,
            transfers: Array(fileTransfers.values),
            localFeatures: localFeatures,
            remoteFeatures: remoteFeatures
        ) else { return }
        let panel = NSSavePanel()
        panel.title = L10n.text("ui.exportDiagnostics", fallback: "Export Bridgey diagnostics")
        panel.nameFieldStringValue = "Bridgey-Diagnostics.json"
        panel.allowedContentTypes = [.json]
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? report.write(to: url, options: .atomic)
    }

    private func prepareFile(_ url: URL) {
        guard let current = session, case .connected = state else { return }
        guard isFeatureAvailable(.files) else { return }
        let expectedSessionID = current.id
        let operationID = UUID()
        let preparationCancellation = FileCancellationToken()
        fileOperationID = operationID
        filePreparationCancellation = preparationCancellation
        beginFileTransferUI()
        fileTransferStatus = "Preparing \(url.lastPathComponent)…"
        diagnostics.record(category: "transfer", event: "send_started")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let transfer = try OutgoingFileTransfer(url: url, cancellation: preparationCancellation)
                DispatchQueue.main.async {
                    guard let self, self.fileOperationID == operationID,
                          let current = self.session, current.id == expectedSessionID,
                          case .connected = self.state else { return }
                    self.filePreparationCancellation = nil
                    guard self.isFeatureAvailable(.files) else {
                        self.fileTransferStatus = "File transfer is turned off on one of your devices"
                        self.fileTransferActive = self.fileTransfers.values.contains(where: { $0.active })
                        return
                    }
                    do {
                        let payload = try JSONEncoder().encode(transfer.offer)
                        let encrypted = try encrypt(payload, key: current.pairingKey!)
                        self.outgoingFiles[transfer.transferID] = transfer
                        self.outgoingFileSources[transfer.transferID] = url
                        self.updateFileTransfer(
                            id: transfer.transferID,
                            name: transfer.displayName,
                            status: "Waiting for Android…",
                            active: true
                        )
                        current.send(PairingMessage(
                            kind: "files.offer",
                            sessionId: current.id,
                            messageId: UUID().uuidString.lowercased(),
                            nonce: encrypted.nonce,
                            ciphertext: encrypted.ciphertext,
                            transferId: transfer.transferID
                        ))
                        self.fileTransferStatus = "Waiting for Android…"
                        self.awaitBluetoothFileReply(transfer, session: current)
                    } catch {
                        self.fileTransferStatus = "Could not prepare the selected file"
                        self.fileTransferActive = self.fileTransfers.values.contains(where: { $0.active })
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    guard self?.fileOperationID == operationID else { return }
                    self?.fileTransferStatus = "Could not read the selected file"
                    self?.fileTransferActive = self?.fileTransfers.values.contains(where: { $0.active }) == true
                    self?.filePreparationCancellation = nil
                }
            }
        }
    }

    // Only the offer and the final acknowledgement need a timer here.
    // The background sender independently bounds each chunk wait.
    private func awaitBluetoothFileReply(_ transfer: OutgoingFileTransfer, session current: Session) {
        guard current.bluetooth != nil else { return }
        let started = transfer.started
        DispatchQueue.main.asyncAfter(deadline: .now() + BluetoothListener.fileTimeout) { [weak self, weak current, weak transfer] in
            guard let self, let current, self.session === current, let transfer,
                  self.outgoingFiles[transfer.transferID] === transfer, transfer.started == started else { return }
            self.cancelFileTransfer(id: transfer.transferID, status: "File transfer timed out")
        }
    }

    func cancelFileTransfer() {
        filePreparationCancellation?.cancel()
        filePreparationCancellation = nil
        let transferIDs = Set(incomingFiles.keys).union(outgoingFiles.keys)
        transferIDs.forEach { transferID in
            markTransferCancelled(transferID)
            session?.send(PairingMessage(kind: "files.cancel", sessionId: session?.id ?? "", transferId: transferID))
        }
        incomingFiles.values.forEach { $0.cancel() }
        incomingFiles.removeAll()
        outgoingFiles.values.forEach { $0.cancel() }
        outgoingFiles.removeAll()
        transferIDs.forEach { markFileTransferFinished(id: $0, status: "Transfer cancelled") }
        fileOperationID = nil
        fileTransferActive = false
        fileTransferStatus = "Transfer cancelled"
    }

    func cancelFileTransfer(id transferID: String, status: String = "Transfer cancelled") {
        markTransferCancelled(transferID)
        session?.send(PairingMessage(kind: "files.cancel", sessionId: session?.id ?? "", transferId: transferID))
        incomingFiles.removeValue(forKey: transferID)?.cancel()
        outgoingFiles.removeValue(forKey: transferID)?.cancel()
        markFileTransferFinished(id: transferID, status: status)
        fileTransferStatus = status
    }

    func retryFileTransfer(id transferID: String) {
        guard let url = outgoingFileSources[transferID] else { return }
        guard session != nil, case .connected = state else {
            markFileTransferFinished(id: transferID, status: "Reconnect before retrying")
            return
        }
        guard isFeatureAvailable(.files) else {
            markFileTransferFinished(id: transferID, status: "File transfer is turned off on one of your devices")
            return
        }
        fileTransfers.removeValue(forKey: transferID)
        outgoingFileSources.removeValue(forKey: transferID)
        diagnostics.record(category: "transfer", event: "retry_started")
        prepareFile(url)
    }

    func clearTransferHistory() {
        let inactiveIDs = fileTransfers.values.filter { !$0.active }.map(\.id)
        inactiveIDs.forEach { outgoingFileSources.removeValue(forKey: $0) }
        fileTransfers = fileTransfers.filter { $0.value.active }
        fileTransferActive = fileTransfers.values.contains(where: { $0.active })
    }

    func showFileTransferWindow() {
        if fileTransferWindow == nil {
            fileTransferWindow = FileTransferWindowController(pairing: self)
        }
        fileTransferWindow?.show()
    }

    func showFileDropWindow() {
        if fileDropWindow == nil {
            fileDropWindow = FileDropWindowController(pairing: self)
        }
        fileDropWindow?.show()
    }

    private func beginFileTransferUI() {
        fileTransferActive = true
        showFileTransferWindow()
    }

    private func startListener() {
        diagnostics.record(category: "transport", event: "listener_started")
        do {
            let listener = try NWListener(using: .tcp, on: 42_458)
            listener.newConnectionHandler = { [weak self] connection in
                DispatchQueue.main.async { self?.accept(connection) }
            }
            listener.stateUpdateHandler = { newState in
                if case .failed = newState {
                    NSLog("PAIRING listener failed")
                }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            state = .failed("Could not start pairing listener")
        }
    }

    private func accept(_ connection: NWConnection) {
        if case .connected = state, usingBluetooth || session?.relay != nil {
            incomingLANCheck.start(connection)
            return
        }
        // The phone may have a working reverse path while our own TCP dial is stuck.
        if waitingForLAN, session?.automaticLANPeer != nil { dismiss() }
        guard !waitingBluetooth, state == .idle, session == nil else { connection.cancel(); return }
        beginIncoming(Session(connection: connection, peerName: "Android device"))
    }

    private func beginIncoming(_ current: Session) {
        current.initiatedLocally = false
        session = current
        remoteBattery = nil
        clearPingStatus()
        quickActions.reset()
        mediaController.reset()
        lastSentBattery = nil
        remoteFeatures = defaultRemoteFeatureState(bluetooth: current.bluetooth != nil || current.relay != nil)
        remoteFeatureStateReceived = false
        clearRemoteCall()
        configure(current, onReady: {})
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self, weak current] in
            guard let self, let current, self.session === current, current.remoteTag == nil else { return }
            current.close()
        }
    }

    private func configure(_ current: Session, onReady: @escaping () -> Void) {
        current.onMessage = { [weak self, weak current] message in
            guard let self, let current, self.session === current else { return }
            if message.sessionId == current.id { self.stopLANProbe() }
            self.receive(message, in: current)
        }
        current.onFailure = { [weak self, weak current] in
            guard let self, let current, self.session === current else { return }
            if self.invitation != nil, current.awaitingLANIntro {
                self.session = nil
                current.close()
                return
            }
            if self.retryLocalAddress(current) { return }
            current.close()
            self.connectionTimeoutWorkItem?.cancel()
            self.heartbeatWorkItem?.cancel()
            self.cancelIncomingFiles()
            self.clearClipboardSendStatus()
            self.clearCallStatus()
            if !self.outgoingFiles.isEmpty {
                self.outgoingFiles.values.forEach { $0.cancel() }
                self.outgoingFiles.removeAll()
                self.fileTransferStatus = "File transfer interrupted"
            }
            if case .connected = self.state {
                self.session = nil
                self.remoteBattery = nil
                self.clearPingStatus()
                self.quickActions.reset()
                self.mediaController.reset()
                self.lastSentBattery = nil
                self.clearRemoteCall()
                self.remoteFeatures = defaultRemoteFeatureState()
                self.remoteFeatureStateReceived = false
                self.state = .idle
                NSLog("TRANSPORT disconnected")
                self.diagnostics.record(category: "transport", event: "disconnected", outcome: "reconnecting")
                self.scheduleReconnect(to: current.remoteDeviceID)
            } else if let id = current.automaticLANPeer?.deviceIDHint {
                self.session = nil
                self.state = .idle
                self.scheduleReconnect(to: id)
            } else if current.relay != nil || current.id.isEmpty || (self.relay != nil && current.code == nil) {
                self.session = nil
                self.state = .idle
                self.scheduleRelay()
            } else {
                self.session = nil
                self.state = .failed("Pairing connection lost")
            }
        }
        if let link = current.bluetooth {
            link.onBytes = { [weak current] data in _ = current?.consume(data) }
            link.onFailure = { [weak current] in current?.onFailure?() }
            link.open()
            return
        }
        guard let connection = current.connection else { current.onFailure?(); return }
        // The relay completed its TLS handshake before entering this session.
        if current.relay != nil {
            current.receive()
            onReady()
            return
        }
        connection.stateUpdateHandler = { [weak self, weak current] newState in
            DispatchQueue.main.async {
                guard let self, let current, self.session === current else { return }
                switch newState {
                case .ready:
                    self.waitingForLAN = false
                    self.diagnostics.record(category: "transport", event: "lan_ready",
                                            outcome: current.initiatedLocally ? "outgoing" : "incoming")
                    NSLog("TRANSPORT connected")
                    current.receive()
                    onReady()
                case .failed, .cancelled:
                    current.onFailure?()
                case let .waiting(error) where localNetworkPermissionDenied(error):
                    guard self.session === current else { return }
                    self.connectionTimeoutWorkItem?.cancel()
                    self.heartbeatWorkItem?.cancel()
                    self.session = nil
                    self.clearPingStatus()
                    self.quickActions.reset()
                    self.mediaController.reset()
                    self.lastSentBattery = nil
                    self.clearRemoteCall()
                    self.remoteFeatureStateReceived = false
                    current.close()
                    self.state = .failed("Local Network access is off. Enable Bridgey in System Settings → Privacy & Security → Local Network.")
                    self.diagnostics.record(category: "transport", event: "local_network_denied", outcome: "permission_required")
                default:
                    break
                }
            }
        }
        connection.start(queue: .main)
    }

    private func sendIntro(_ current: Session) throws {
        guard let channel = current.channel else { throw PairingError.invalidMessage }
        let tag = channel.tag(id: deviceID, publicKey: identity.publicKey, local: true)
        current.localTag = tag
        current.send(PairingMessage(kind: "pairing.intro", sessionId: current.id, deviceId: tag,
                                    messageId: current.invitationID, manualPairing: current.selection == nil ? nil : true))
    }

    private func receive(_ message: PairingMessage, in current: Session) {
        do {
            if current.channel == nil {
                guard message.kind == (current.initiatedLocally ? "pairing.answer" : "pairing.offer"),
                      UUID(uuidString: message.sessionId)?.uuidString.lowercased() == message.sessionId,
                      message.deviceId == nil, message.deviceName == nil, message.identityKey == nil
                else { throw PairingError.invalidMessage }
            } else {
                guard message.sessionId == current.id, message.kind != "pairing.offer", message.kind != "pairing.answer",
                      current.remoteTag != nil || message.kind == "pairing.intro" || message.kind == "pairing.cancel",
                      message.kind.hasPrefix("pairing.") || current.localConfirmed && current.remoteConfirmed
                else { throw PairingError.invalidMessage }
            }
            if current.bluetooth != nil {
                guard BluetoothListener.kinds.contains(message.kind),
                      message.kind == "pairing.offer" || message.sessionId == current.id,
                      message.kind.hasPrefix("pairing.") || current.localConfirmed && current.remoteConfirmed
                else { throw PairingError.invalidMessage }
            }
            if let config = current.relay {
                guard config == relay, trustedIdentityKey(config.peer) != nil, message.sessionId == current.id,
                      current.allowsRelayMessage(message.kind) else { throw PairingError.invalidMessage }
                switch message.kind {
                case "pairing.answer":
                    guard current.pairingKey == nil else { throw PairingError.invalidMessage }
                case "pairing.intro":
                    guard current.channel != nil else { throw PairingError.invalidMessage }
                case "pairing.confirm":
                    guard current.pairingKey != nil, !current.remoteConfirmed else { throw PairingError.invalidMessage }
                case "pairing.offer": throw PairingError.invalidMessage
                case "pairing.cancel": current.onFailure?(); return
                default:
                    guard current.remoteConfirmed && current.localConfirmed else { throw PairingError.invalidMessage }
                }
            }
            switch message.kind {
            case "relay.result":
                receiveRelayResult(message, in: current)
            case "quick.request", "quick.result":
                receiveQuickPayload(message, current: current)
            case "heartbeat.ping":
                guard message.sessionId == current.id, case .connected = state else { return }
                current.heartbeatSupported = true
                current.send(PairingMessage(kind: "heartbeat.pong", sessionId: current.id, messageId: message.messageId))
            case "heartbeat.pong":
                guard message.sessionId == current.id, case .connected = state else { return }
                current.heartbeatSupported = true
            case "pairing.offer":
                guard !current.initiatedLocally, current.pairingKey == nil else { throw PairingError.invalidMessage }
                guard let publicKey = message.publicKey else { throw PairingError.invalidMessage }
                current.id = message.sessionId
                current.peerName = "Android"
                try current.acceptShare(publicKey)
            case "pairing.answer":
                guard current.initiatedLocally, current.pairingKey == nil, message.sessionId == current.id,
                      let publicKey = message.publicKey else { throw PairingError.invalidMessage }
                try current.acceptShare(publicKey)
                try sendIntro(current)
            case "pairing.intro":
                guard let channel = current.channel, current.remoteTag == nil,
                      let tag = message.deviceId, tag.utf8.count == 44, Data(base64Encoded: tag)?.count == 32
                else { throw PairingError.invalidMessage }
                if !current.initiatedLocally {
                    guard current.acceptIncomingIntro(message.messageId, invitation: invitation) else {
                        // Keep the QR panel idle. A late cancellation must not fail the next scan.
                        session = nil
                        diagnostics.record(category: "pairing", event: "invitation_mismatch")
                        return
                    }
                    if current.invitationID != nil { invitation = nil }
                } else if message.messageId != nil { throw PairingError.invalidMessage }
                current.remoteTag = tag
                let known = trustRegistry.devices.first {
                    channel.tag(id: $0.id, publicKey: $0.identityKey, local: false) == tag
                }
                if let expected = current.relay?.peer ?? current.returningPeer, known?.id != expected {
                    throw PairingError.invalidMessage
                }
                if current.legacy07 {
                    guard let known, Migration07().permits(known.id, known.identityKey) else { throw PairingError.invalidMessage }
                }
                if let known {
                    current.remoteDeviceID = known.id
                    current.peerName = known.name
                }
                if !current.initiatedLocally { try sendIntro(current) }
                authenticateOrPrompt(current, explicitRequest: !current.initiatedLocally && message.manualPairing == true &&
                    current.bluetooth == nil && current.relay == nil && current.invitationID == nil)
            case "pairing.confirm":
                guard current.pairingKey != nil, !current.remoteConfirmed, message.sessionId == current.id,
                      let remoteID = message.deviceId, UUID(uuidString: remoteID)?.uuidString.lowercased() == remoteID,
                      current.remoteDeviceID.isEmpty || current.remoteDeviceID == remoteID,
                      let identityKey = message.identityKey, let tag = current.remoteTag,
                      current.channel?.tag(id: remoteID, publicKey: identityKey, local: false) == tag,
                      let proof = message.proof,
                      let signature = message.signature,
                      !current.legacy07 || (remoteID == current.returningPeer && trustedIdentityKey(remoteID) == identityKey &&
                          Migration07().permits(remoteID, identityKey)),
                      trustedIdentityKey(remoteID).map({ $0 == identityKey }) ?? true,
                      verifyConfirmationProof(
                        proof,
                        key: current.pairingKey!,
                        sessionID: current.id,
                        deviceID: remoteID,
                        identityKey: identityKey
                      ),
                      verifySignature(signature, identityKey: identityKey, data: authTranscript(current))
                else { throw PairingError.invalidMessage }
                current.remoteDeviceID = remoteID
                current.remoteIdentityKey = identityKey
                current.remoteConfirmed = true
                if let selection = current.selection {
                    guard current.initiatedLocally, case .verification = state,
                          selection.matches(deviceID: remoteID, verifiedKey: identityKey) else {
                        throw PairingError.invalidMessage
                    }
                    // Release the initiating user's approval only after checking
                    // the other device's proof, signature and selected identity.
                    confirm(current)
                } else {
                    completeIfConfirmed(current)
                }
            case "pairing.cancel":
                cancel()
            case "features.update":
                guard case .connected = state,
                      message.sessionId == current.id,
                      let messageID = message.messageId,
                      current.acceptMessageID(messageID),
                      let nonce = message.nonce,
                      let ciphertext = message.ciphertext,
                      let plaintext = try? decrypt(nonce: nonce, ciphertext: ciphertext, key: current.pairingKey!),
                      let payload = try? JSONDecoder().decode(FeatureStatePayload.self, from: plaintext),
                      let received = payload.peerFeatures else {
                    throw PairingError.invalidMessage
                }
                let name = String(payload.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
                if !name.isEmpty, name != current.peerName, name.rangeOfCharacter(from: .controlCharacters) == nil {
                    current.peerName = name
                    saveTrust(current)
                    state = .connected(deviceID: current.remoteDeviceID, peerName: name)
                }
                current.binaryFiles = !current.legacy07 && payload.features[BlockFrame.capability] == true
                screen.bind(!current.legacy07 && payload.features["screen_v1"] == true ? current : nil,
                            video: payload.features[VideoUnit.capability] == true)
                // Only an authenticated Android feature update can unlock this relay session.
                // Acknowledge it before starting any producers such as media state.
                if current.updateRelayAccess(payload) { sendFeatureState() }
                current.peerSharesCallStatus = payload.sharesCallStatus
                remoteFeatures = received
                remoteInput.policyChanged()
                remoteFeatureStateReceived = true
                if !isFeatureAvailable(.links) { quickActions.reset() }
                mediaController.reset()
                mediaController.refresh()
                if remoteFeatures[.battery] == false { remoteBattery = nil }
                if remoteFeatures[.ping] == false { clearPingStatus() }
                if remoteFeatures[.clipboard] == false { clearClipboardSendStatus() }
                if !canShowRemoteCalls { clearRemoteCall() }
                if remoteFeatures[.calls] == false { clearCallStatus() }
                if remoteFeatures[.files] == false && fileTransferActive {
                    cancelFileTransfer()
                    fileTransferStatus = nil
                }
                if remoteFeatures[.findDevice] == false {
                    stopMacSound()
                    androidRinging = false
                }
                flushPendingCallIfPossible()
                publishLocalBattery(force: true)
            case "ping.request":
                try receivePing(message, in: current)
            case "ping.ack":
                guard message.sessionId == current.id,
                      message.messageId == pingRequestID else { return }
                pingRequestID = nil
            case "clipboard.update", "clipboard.rich":
                guard featureEnabled(.clipboard, current: current) else {
                    current.send(PairingMessage(
                        kind: "clipboard.rejected",
                        sessionId: current.id,
                        messageId: message.messageId
                    ))
                    sendFeatureState()
                    return
                }
                guard case .connected = state,
                      message.sessionId == current.id,
                      let messageID = message.messageId,
                      current.acceptMessageID(messageID),
                      let nonce = message.nonce,
                      let ciphertext = message.ciphertext,
                      let plaintext = try? decrypt(nonce: nonce, ciphertext: ciphertext, key: current.pairingKey!) else {
                    throw PairingError.invalidMessage
                }
                let text: String
                let html: String?
                if message.kind == "clipboard.rich" {
                    guard let payload = try? JSONDecoder().decode(RichClipboardContent.self, from: plaintext),
                          let content = payload.validated() else { throw PairingError.invalidMessage }
                    text = content.text
                    html = content.html
                } else {
                    guard let decoded = String(data: plaintext, encoding: .utf8),
                          clipboardTextFits(decoded) else { throw PairingError.invalidMessage }
                    text = decoded
                    html = nil
                }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                if let html { NSPasteboard.general.setData(Data(html.utf8), forType: .html) }
                diagnostics.record(category: "clipboard", event: html == nil ? "text_received" : "rich_received")
                NSLog("PLUGIN clipboard received")
                current.send(PairingMessage(kind: "clipboard.ack", sessionId: current.id, messageId: messageID))
            case "clipboard.ack":
                guard message.messageId == clipboardSendID else { return }
                clipboardTimeoutWorkItem?.cancel()
                clipboardTimeoutWorkItem = nil
                clipboardSendID = nil
                clipboardStatus = "Delivered"
                NSLog("PLUGIN clipboard acknowledged")
            case "clipboard.rejected":
                guard message.messageId == clipboardSendID else { return }
                clipboardTimeoutWorkItem?.cancel()
                clipboardTimeoutWorkItem = nil
                clipboardSendID = nil
                clipboardStatus = "Clipboard is turned off on Android"
            case "find.start":
                try receiveFindCommand(message, in: current, start: true)
            case "find.stop":
                try receiveFindCommand(message, in: current, start: false)
            case "find.started":
                try receiveFindAcknowledgement(message, in: current, started: true)
            case "find.stopped":
                try receiveFindAcknowledgement(message, in: current, started: false)
            case "battery.update":
                guard featureEnabled(.battery, current: current) else { return }
                guard case .connected = state,
                      message.sessionId == current.id,
                      let messageID = message.messageId,
                      current.acceptMessageID(messageID),
                      let nonce = message.nonce,
                      let ciphertext = message.ciphertext,
                      let plaintext = try? decrypt(nonce: nonce, ciphertext: ciphertext, key: current.pairingKey!),
                      let payload = try? JSONDecoder().decode(BatteryPayload.self, from: plaintext),
                      (0...100).contains(payload.level) else {
                    throw PairingError.invalidMessage
                }
                remoteBattery = RemoteBatteryStatus(level: payload.level, isCharging: payload.isCharging)
                NSLog("PLUGIN battery received")
            case "notifications.post":
                guard isFeatureAvailable(.notifications) else { return }
                guard case .connected = state,
                      message.sessionId == current.id,
                      let messageID = message.messageId,
                      current.acceptMessageID(messageID),
                      let nonce = message.nonce,
                      let ciphertext = message.ciphertext,
                      let plaintext = try? decrypt(nonce: nonce, ciphertext: ciphertext, key: current.pairingKey!),
                      let payload = try? JSONDecoder().decode(RemoteNotificationPayload.self, from: plaintext),
                      !payload.packageName.isEmpty,
                      !payload.applicationName.isEmpty,
                      payload.callType == nil || normalizedRemoteCallType(payload.callType) != nil,
                      (!payload.title.isEmpty || !payload.text.isEmpty) else {
                    throw PairingError.invalidMessage
                }
                if payload.callType != nil {
                    guard canShowRemoteCalls else { return }
                    updateRemoteCall(payload, deviceID: current.remoteDeviceID)
                } else {
                    // A missed-call notification can replace the ringing card under the same ID.
                    removeCallCard(payload.notificationId, deviceID: current.remoteDeviceID)
                    guard notificationApps.accepts(package: payload.packageName, name: payload.applicationName,
                                                    icon: payload.applicationIcon) else { return }
                    recordNotificationHistory(payload, deviceID: current.remoteDeviceID)
                }
                if shouldUseSystemNotification(callType: payload.callType) {
                    postNotification(payload, deviceID: current.remoteDeviceID)
                }
            case "notifications.remove":
                guard isFeatureAvailable(.notifications),
                      let reference = try receiveNotificationReference(message, in: current) else { return }
                removeRemoteNotification(reference.notificationId, deviceID: current.remoteDeviceID)
            case "calls.started", "calls.confirmation_required", "calls.rejected":
                guard isFeatureAvailable(.calls), let callRequestID, message.messageId == callRequestID else { return }
                callTimeoutWorkItem?.cancel()
                callTimeoutWorkItem = nil
                self.callRequestID = nil
                switch message.kind {
                case "calls.started": setTransientCallStatus("Call started on Android")
                case "calls.confirmation_required": setTransientCallStatus("Confirm the call from the Android notification")
                default: setTransientCallStatus("Android rejected the call request")
                }
            case "files.offer":
                guard featureEnabled(.files, current: current),
                      (current.bluetooth == nil && current.relay == nil) || remoteFeatures[.files] == true else {
                    current.send(PairingMessage(
                        kind: "files.rejected",
                        sessionId: current.id,
                        transferId: message.transferId
                    ))
                    sendFeatureState()
                    return
                }
                guard case .connected = state,
                      message.sessionId == current.id,
                      let messageID = message.messageId,
                      current.acceptMessageID(messageID),
                      let nonce = message.nonce,
                      let ciphertext = message.ciphertext,
                      let plaintext = try? decrypt(nonce: nonce, ciphertext: ciphertext, key: current.pairingKey!),
                      let offer = try? JSONDecoder().decode(FileOfferPayload.self, from: plaintext),
                      UUID(uuidString: offer.transferId) != nil,
                      !offer.name.isEmpty,
                      offer.size >= 0,
                      offer.size <= 10 * 1024 * 1024 * 1024,
                      Data(base64Encoded: offer.sha256)?.count == 32 else {
                    throw PairingError.invalidMessage
                }
                guard incomingFiles[offer.transferId] == nil else { throw PairingError.invalidMessage }
                let transfer = try IncomingFileTransfer(offer: offer, directoryAccess: settings.receiveDirectoryAccess())
                incomingFiles[offer.transferId] = transfer
                beginFileTransferUI()
                fileTransferStatus = "Receiving \(transfer.displayName): \(transfer.progressStatus(force: true)!)"
                updateFileTransfer(id: offer.transferId, name: transfer.displayName, status: fileTransferStatus!, active: true)
                current.send(PairingMessage(
                    kind: "files.accept",
                    sessionId: current.id,
                    transferId: offer.transferId
                ))
                NSLog("PLUGIN file accepted")
            case let kind where kind.hasPrefix("input."):
                receiveRemoteInput(message, in: current)
            case "screen.offer", "screen.accept", "screen.hevc.offer", "screen.hevc.accept", "screen.hevc.failed",
                "screen.frame", "screen.ack", "screen.stop", "screen.touch.ready", "screen.touch.paused",
                "screen.viewer.pause", "screen.viewer.resume":
                guard current.relay == nil, current.bluetooth == nil, case .connected = state,
                      let id = message.messageId, current.acceptMessageID(id) else { return }
                screen.receive(message, from: current)
            case "files.chunk":
                if let transferID = message.transferId,
                   incomingFiles[transferID] == nil,
                   cancelledTransferIDs.contains(transferID) { return }
                guard case .connected = state,
                      message.sessionId == current.id,
                      let messageID = message.messageId,
                      current.acceptMessageID(messageID),
                      let transferID = message.transferId,
                      let sequence = message.sequence,
                      let transfer = incomingFiles[transferID] else { throw PairingError.invalidMessage }
                let chunk: Data
                if let data = message.block {
                    chunk = data
                } else if let nonce = message.nonce, let body = message.ciphertext, let key = current.pairingKey {
                    chunk = try decrypt(nonce: nonce, ciphertext: body, key: key)
                } else { throw PairingError.invalidMessage }
                if current.bluetooth != nil && chunk.count > BluetoothListener.fileChunkSize {
                    throw PairingError.invalidMessage
                }
                try transfer.append(chunk, sequence: sequence)
                if current.bluetooth != nil {
                    current.send(PairingMessage(kind: "files.chunk.ack", sessionId: current.id,
                                                transferId: transferID, sequence: sequence))
                }
                if let progress = transfer.progressStatus() {
                    fileTransferStatus = "Receiving \(transfer.displayName): \(progress)"
                    updateFileTransfer(id: transferID, name: transfer.displayName, status: fileTransferStatus!, active: true)
                }
            case "files.complete":
                guard case .connected = state,
                      message.sessionId == current.id,
                      let messageID = message.messageId,
                      current.acceptMessageID(messageID),
                      let nonce = message.nonce,
                      let ciphertext = message.ciphertext,
                      let plaintext = try? decrypt(nonce: nonce, ciphertext: ciphertext, key: current.pairingKey!),
                      let completion = try? JSONDecoder().decode(FileCompletePayload.self, from: plaintext) else {
                    throw PairingError.invalidMessage
                }
                guard let transfer = incomingFiles.removeValue(forKey: completion.transferId) else {
                    if cancelledTransferIDs.contains(completion.transferId) { return }
                    throw PairingError.invalidMessage
                }
                do {
                    let destination = try transfer.finish(expectedHash: completion.sha256)
                    let folder = destination.deletingLastPathComponent().path
                    fileTransferStatus = "Saved \(transfer.displayName) to \(folder)"
                    current.send(PairingMessage(
                        kind: "files.complete.ack",
                        sessionId: current.id,
                        transferId: completion.transferId
                    ))
                    updateFileTransfer(id: completion.transferId, name: transfer.displayName, status: fileTransferStatus!, active: false)
                    NSWorkspace.shared.activateFileViewerSelecting([destination])
                    NSLog("PLUGIN file received")
                } catch {
                    transfer.cancel()
                    fileTransferStatus = "File verification failed"
                    throw error
                }
            case "files.accept":
                if let transferID = message.transferId,
                   outgoingFiles[transferID] == nil,
                   cancelledTransferIDs.contains(transferID) { return }
                guard case .connected = state,
                      message.sessionId == current.id,
                      let transferID = message.transferId,
                      let transfer = outgoingFiles[transferID] else { throw PairingError.invalidMessage }
                guard !transfer.started else { return }
                updateFileTransfer(id: transferID, name: transfer.displayName, status: "Sending \(transfer.displayName)…", active: true)
                transfer.send(
                    through: current,
                    key: current.pairingKey!,
                    status: { [weak self] value in
                        guard let self, self.outgoingFiles[transferID] === transfer,
                              !transfer.isCancelled,
                              !self.cancelledTransferIDs.contains(transferID) else { return }
                        self.fileTransferStatus = value
                        self.updateFileTransfer(id: transferID, name: transfer.displayName, status: value, active: true)
                    },
                    completion: { [weak self, weak current] result in
                        guard let self, let current, self.session === current else { return }
                        switch result {
                        case let .success(completion):
                            guard !transfer.isCancelled,
                                  self.outgoingFiles[transferID] === transfer,
                                  !self.cancelledTransferIDs.contains(transferID) else { return }
                            current.send(completion)
                            self.awaitBluetoothFileReply(transfer, session: current)
                        case .failure:
                            guard self.outgoingFiles.removeValue(forKey: transferID) === transfer else { return }
                            if current.bluetooth != nil {
                                self.markTransferCancelled(transferID)
                                current.send(PairingMessage(kind: "files.cancel", sessionId: current.id, transferId: transferID))
                            }
                            if transfer.isCancelled {
                                self.fileTransferStatus = "Transfer cancelled"
                                self.markFileTransferFinished(id: transferID, status: "Transfer cancelled")
                                return
                            } else {
                                self.fileTransferStatus = "File transfer failed"
                            }
                            self.fileTransferActive = self.fileTransfers.values.contains(where: { $0.active })
                            self.fileOperationID = nil
                            self.updateFileTransfer(id: transferID, name: transfer.displayName, status: self.fileTransferStatus!, active: false)
                        }
                    }
                )
            case "files.rejected":
                guard let transferID = message.transferId,
                      let transfer = outgoingFiles.removeValue(forKey: transferID) else { return }
                transfer.cancel()
                markTransferCancelled(transferID)
                markFileTransferFinished(id: transferID, status: "File transfer is turned off on Android")
                fileOperationID = nil
                filePreparationCancellation = nil
                fileTransferStatus = "File transfer is turned off on Android"
            case "files.complete.ack":
                guard let transferID = message.transferId,
                      let transfer = outgoingFiles.removeValue(forKey: transferID) else { return }
                outgoingFileSources.removeValue(forKey: transferID)
                fileTransferStatus = "\(transfer.displayName) saved on Android"
                updateFileTransfer(id: transferID, name: transfer.displayName, status: fileTransferStatus!, active: false)
                fileTransferActive = fileTransfers.values.contains(where: { $0.active })
                fileOperationID = nil
                filePreparationCancellation = nil
                NSLog("PLUGIN file sent")
            case "files.cancel":
                guard let transferID = message.transferId else { return }
                markTransferCancelled(transferID)
                incomingFiles.removeValue(forKey: transferID)?.cancel()
                outgoingFiles.removeValue(forKey: transferID)?.cancel()
                markFileTransferFinished(id: transferID, status: "Transfer cancelled by Android")
                fileOperationID = nil
                fileTransferStatus = "Transfer cancelled by Android"
                current.send(PairingMessage(kind: "files.cancel.ack", sessionId: current.id, transferId: transferID))
                NSLog("PLUGIN file cancellation received")
            case "files.cancel.ack":
                if let transferID = message.transferId, fileTransfers[transferID]?.active == true {
                    markFileTransferFinished(id: transferID, status: "Transfer cancelled")
                }
            case "files.chunk.ack":
                if let transferID = message.transferId, let sequence = message.sequence {
                    outgoingFiles[transferID]?.acknowledge(sequence: sequence)
                }
            default:
                break
            }
        } catch {
            if current.relay != nil || (invitation != nil && current.awaitingLANIntro) {
                current.onFailure?()
                return
            }
            current.close()
            state = .failed("Invalid pairing message")
            diagnostics.record(category: "protocol", event: "message_rejected", outcome: "session_closed")
        }
    }

    private func completeIfConfirmed(_ current: Session) {
        if current.localConfirmed && current.remoteConfirmed {
            guard session === current else { return }
            if current.legacy07 {
                let id = current.remoteDeviceID
                guard id == current.returningPeer, trustedIdentityKey(id) == current.remoteIdentityKey,
                      Migration07().permits(id, current.remoteIdentityKey) else { current.close(); return }
            } else { Migration07().retire(current.remoteDeviceID) }
            connectionTimeoutWorkItem?.cancel()
            saveTrust(current)
            state = .connected(deviceID: current.remoteDeviceID, peerName: current.peerName)
            diagnostics.record(category: "pairing", event: "connected")
            reconnectAttempt = 0
            reconnectWorkItem?.cancel()
            sendFeatureState()
            publishLocalBattery(force: true)
            if current.relay != nil {
                observeLANReturn(discoveredPeers, recheckRelay: true)
            } else if current.bluetooth == nil {
                current.sendHeartbeat()
            }
            scheduleHeartbeat(for: current)
            NSLog("PAIRING verified")
        }
    }

    private func sendFeatureState() {
        guard let current = session, case .connected = state, let key = current.pairingKey else { return }
        var features = Dictionary(uniqueKeysWithValues: BridgeyFeature.allCases.map {
            ($0.rawValue, featureEnabled($0, current: current))
        })
        features["screen_v1"] = !current.legacy07 && current.relay == nil && current.bluetooth == nil
        features[VideoUnit.capability] = features["screen_v1"] == true && HEVC.canDecode
        features["screen_touch_v1"] = features["screen_v1"] == true
        features["screen_auto_view_v1"] = features["screen_v1"] == true
        features["screen_viewer_pause_v1"] = features["screen_v1"] == true
        features[BlockFrame.capability] = !current.legacy07
        if current.relay != nil { features[RelayConfiguration.extendedFlag] = current.extendedRelay }
        guard let payload = try? JSONEncoder().encode(FeatureStatePayload(name: deviceName, version: 1, features: features)),
              let encrypted = try? encrypt(payload, key: key) else { return }
        current.send(PairingMessage(
            kind: "features.update",
            sessionId: current.id,
            messageId: UUID().uuidString.lowercased(),
            nonce: encrypted.nonce,
            ciphertext: encrypted.ciphertext
        ))
    }

    private func cancelIncomingFiles() {
        filePreparationCancellation?.cancel()
        let hadActiveTransfers = fileTransfers.values.contains(where: { $0.active })
        incomingFiles.values.forEach { $0.cancel() }
        incomingFiles.removeAll()
        outgoingFiles.values.forEach { $0.cancel() }
        outgoingFiles.removeAll()
        fileTransfers = recoverInterruptedTransfers(fileTransfers)
        fileTransferActive = false
        fileOperationID = nil
        filePreparationCancellation = nil
        if fileTransferStatus?.hasPrefix("Receiving ") == true {
            fileTransferStatus = "File transfer interrupted"
        }
        if hadActiveTransfers {
            diagnostics.record(category: "transfer", event: "interrupted", outcome: "retry_available")
        }
    }

    private func markTransferCancelled(_ transferID: String) {
        cancelledTransferIDs.insert(transferID)
        if cancelledTransferIDs.count > 64, let first = cancelledTransferIDs.first {
            cancelledTransferIDs.remove(first)
        }
    }

    private func updateFileTransfer(id: String, name: String, status: String, active: Bool) {
        let previous = fileTransfers[id]
        fileTransfers[id] = FileTransferRow(
            id: id,
            name: name,
            status: status,
            active: active,
            startedAt: previous?.startedAt ?? Date(),
            retryable: !active && outgoingFileSources[id] != nil
        )
        pruneTransferHistory()
        fileTransferActive = fileTransfers.values.contains(where: { $0.active })
    }

    private func markFileTransferFinished(id: String, status: String) {
        guard let transfer = fileTransfers[id] else { return }
        fileTransfers[id] = FileTransferRow(
            id: transfer.id,
            name: transfer.name,
            status: status,
            active: false,
            startedAt: transfer.startedAt,
            retryable: outgoingFileSources[id] != nil
        )
        pruneTransferHistory()
        fileTransferActive = fileTransfers.values.contains(where: { $0.active })
    }

    private func pruneTransferHistory() {
        let active = fileTransfers.values.filter { $0.active }
        let history = fileTransfers.values.filter { !$0.active }
            .sorted { $0.startedAt > $1.startedAt }
            .prefix(maximumTransferHistory)
        fileTransfers = Dictionary(uniqueKeysWithValues: (active + Array(history)).map { ($0.id, $0) })
    }

    private func authenticateOrPrompt(_ current: Session, explicitRequest: Bool = false) {
        if !explicitRequest, current.selection == nil, trustedIdentityKey(current.remoteDeviceID) != nil {
            confirm(current)
        } else if current.relay != nil || current.returningPeer != nil {
            current.close()
        } else {
            state = .verification(peerName: current.peerName, code: current.code!)
            if explicitRequest || current.selection != nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self, weak current] in
                    guard let self, let current, self.session === current, case .verification = self.state else { return }
                    self.cancel()
                }
            }
        }
    }

    private func authTranscript(_ current: Session) -> Data {
        current.transcript()
    }

    private func trustedIdentityKey(_ deviceID: String) -> String? {
        trustRegistry.identityKey(for: deviceID)
    }

    private func verifySignature(_ value: String, identityKey: String, data: Data) -> Bool {
        guard let publicData = Data(base64Encoded: identityKey),
              let signatureData = Data(base64Encoded: value),
              let publicKey = try? P256.Signing.PublicKey(x963Representation: publicData),
              let signature = try? P256.Signing.ECDSASignature(derRepresentation: signatureData) else { return false }
        return publicKey.isValidSignature(signature, for: data)
    }

    private func connectTrustedPeerIfNeeded(_ peers: [DiscoveredPeer], target: String? = nil) {
        guard state == .idle, invitation == nil, !waitingBluetooth, session == nil,
              let peer = LANReconnect.candidate(peers, localID: deviceID, trusted: trustedDeviceIDs, target: target)
        else { return }
        pair(peer, automatic: true)
    }

    private func scheduleReconnect(to target: String?) {
        reconnectWorkItem?.cancel()
        scheduleRelay()
        guard let target, LANReconnect.candidate(discoveredPeers, localID: deviceID, trusted: trustedDeviceIDs,
                                                 target: target) != nil else { return }
        // Give a configured relay a chance after the first local retry. An
        // unreachable relay must never suppress all subsequent LAN attempts.
        let delay = max(reconnectDelay(attempt: reconnectAttempt), relay != nil && reconnectAttempt > 0 ? 12 : 0)
        reconnectAttempt += 1
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.connectTrustedPeerIfNeeded(self.discoveredPeers, target: target)
        }
        reconnectWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func scheduleConnectionTimeout(for current: Session) {
        connectionTimeoutWorkItem?.cancel()
        let timeout = DispatchWorkItem { [weak self, weak current] in
            guard let self, let current, self.session === current else { return }
            guard case .connecting = self.state else { return }
            self.diagnostics.record(category: "transport", event: "connect_timeout",
                                    outcome: self.waitingForLAN ? "tcp" : "handshake")
            self.session = nil
            current.close()
            self.state = .idle
            NSLog("TRANSPORT connection timed out")
            self.scheduleReconnect(to: current.returningPeer)
        }
        connectionTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: timeout)
    }

    func checkLANConnection() {
        guard case .connected = state, let current = session,
              lanProbe.begin(direct: current.bluetooth == nil && current.relay == nil,
                             supported: current.heartbeatSupported, transferring: fileTransferActive) else { return }
        sendLANProbe(current)
    }

    private func sendLANProbe(_ current: Session) {
        guard let phase = lanProbe.phase else { return }
        current.sendHeartbeat()
        let work = DispatchWorkItem { [weak self, weak current] in
            guard let self, let current, self.session === current, self.lanProbe.phase == phase,
                  case .connected = self.state else { return }
            if self.lanProbe.timedOut() {
                self.diagnostics.record(category: "transport", event: "lan_probe", outcome: "timeout")
                current.onFailure?()
            } else {
                self.checkingLAN = true
                self.sendLANProbe(current)
            }
        }
        lanProbeWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + phase.timeout, execute: work)
    }

    private func stopLANProbe() {
        lanProbeWorkItem?.cancel()
        lanProbeWorkItem = nil
        lanProbe.reset()
        if checkingLAN { checkingLAN = false }
    }

    private func scheduleHeartbeat(for current: Session) {
        heartbeatWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self, weak current] in
            guard let self, let current, self.session === current, case .connected = self.state else { return }
            if heartbeatExpired(supported: current.heartbeatSupported, lastReceivedAt: current.lastReceivedAt) {
                NSLog("TRANSPORT heartbeat timed out")
                current.onFailure?()
                return
            }
            self.checkLANConnection()
            if self.lanProbe.phase == nil { current.sendHeartbeat() }
            self.publishLocalBattery()
            self.mediaController.refresh()
            self.scheduleHeartbeat(for: current)
        }
        heartbeatWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
    }

    private func postNotification(_ payload: RemoteNotificationPayload, deviceID: String) {
        let identifier = remoteNotificationRequestIdentifier(deviceID: deviceID, notificationID: payload.notificationId)
        let content = UNMutableNotificationContent()
        content.title = payload.callType == nil ? payload.applicationName : L10n.callLabel(remoteCallStatusTitle(payload.callType))
        content.subtitle = payload.title
        content.body = payload.callType == nil ? payload.text : remoteCallDetail(payload.text, type: payload.callType)
        content.sound = alertedNotificationIdentifiers.insert(identifier) ? .default : nil
        content.categoryIdentifier = notificationCategoryIdentifier(for: payload, deviceID: deviceID)
        if let attachment = notificationIconAttachment(for: payload) {
            content.attachments = [attachment]
        }
        content.userInfo = [
            "androidPackage": payload.packageName,
            "androidNotificationId": payload.notificationId,
            "androidDeviceId": deviceID,
        ]
        let request = UNNotificationRequest(
            identifier: identifier,
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request) { error in
            if let error {
                NSLog("PLUGIN notification delivery failed code=%ld", (error as NSError).code)
            } else {
                NSLog("PLUGIN notification received")
            }
        }
    }

    private var canShowRemoteCalls: Bool {
        session?.peerSharesCallStatus == true && isFeatureAvailable(.calls) && isFeatureAvailable(.notifications)
    }

    func performRemoteCallAction(_ action: RemoteCallAction) {
        guard canShowRemoteCalls, let call = remoteCall, call.actions.contains(action) else { return }
        performAndroidNotificationAction(
            call.notificationID,
            deviceID: call.deviceID,
            actionToken: action.id,
            replyText: nil
        )
    }

    func hideCallOverlay() {
        if let call = remoteCall {
            hiddenCallOverlayIdentities.insert(callOverlayIdentity(call.notificationID, deviceID: call.deviceID))
        }
        callOverlayWindow.hide()
    }

    private func updateRemoteCall(_ payload: RemoteNotificationPayload, deviceID: String) {
        guard let callType = normalizedRemoteCallType(payload.callType) else { return }
        let identity = callOverlayIdentity(payload.notificationId, deviceID: deviceID)
        clearCallStatus()
        let actions = (payload.actions ?? []).filter { !$0.allowsReply }.prefix(4).map {
            RemoteCallAction(id: $0.actionToken, title: $0.title)
        }
        activeRemoteCalls.update(RemoteCallStatus(
            notificationID: payload.notificationId,
            deviceID: deviceID,
            applicationName: payload.applicationName,
            caller: payload.title,
            detail: remoteCallDetail(payload.text, type: callType),
            type: callType,
            actions: actions
        ))
        publishRemoteCall()
        if callType == "incoming", !audibleCallIdentities.contains(identity) {
            NSSound.beep()
            audibleCallIdentities.insert(identity)
        }
    }

    private func publishRemoteCall() {
        remoteCall = activeRemoteCalls.mostRelevant
        mediaController.callChanged(active: activeRemoteCalls.pausesMedia)
        if let call = remoteCall,
           !hiddenCallOverlayIdentities.contains(callOverlayIdentity(call.notificationID, deviceID: call.deviceID)) {
            callOverlayWindow.show()
        } else {
            callOverlayWindow.hide()
        }
    }

    func clearNotificationHistory() {
        notificationHistoryStore.clear()
        notificationHistory = []
    }

    private func recordNotificationHistory(_ payload: RemoteNotificationPayload, deviceID: String) {
        guard settings.notificationHistoryEnabled else { return }
        let item = NotificationHistoryItem(
            id: remoteNotificationRequestIdentifier(deviceID: deviceID, notificationID: payload.notificationId),
            packageName: String(payload.packageName.prefix(256)),
            applicationName: String(payload.applicationName.prefix(128)),
            title: String(payload.title.prefix(1_024)),
            text: String(payload.text.prefix(8_192)),
            receivedAt: Date()
        )
        notificationHistory = notificationHistoryStore.record(item, in: notificationHistory)
    }

    private func notificationIconAttachment(for payload: RemoteNotificationPayload) -> UNNotificationAttachment? {
        guard let data = remoteNotificationIconData(payload.applicationIcon) else { return nil }
        let fileManager = FileManager.default
        guard let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let directory = caches.appendingPathComponent("Bridgey/NotificationIcons", isDirectory: true)
        let file = directory.appendingPathComponent(
            remoteNotificationIconFileName(packageName: payload.packageName, data: data)
        )
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            if !fileManager.fileExists(atPath: file.path) { try data.write(to: file, options: .atomic) }
            return try UNNotificationAttachment(
                identifier: "android-app-icon",
                url: file,
                options: [UNNotificationAttachmentOptionsTypeHintKey: UTType.png.identifier]
            )
        } catch {
            NSLog("PLUGIN notification icon attachment failed code=%ld", (error as NSError).code)
            return nil
        }
    }

    private func notificationCategoryIdentifier(for payload: RemoteNotificationPayload, deviceID: String) -> String {
        let actions = (payload.actions ?? []).prefix(4).compactMap { action -> UNNotificationAction? in
            guard action.actionToken.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
                  !action.title.isEmpty,
                  action.title.count <= 64 else { return nil }
            if action.allowsReply {
                return UNTextInputNotificationAction(
                    identifier: action.actionToken,
                    title: action.title,
                    options: [],
                    textInputButtonTitle: "Send",
                    textInputPlaceholder: "Reply"
                )
            }
            return UNNotificationAction(identifier: action.actionToken, title: action.title, options: [])
        }
        guard !actions.isEmpty else { return "bridgey.android.notification" }
        let categoryID = remoteNotificationCategoryIdentifier(
            deviceID: deviceID,
            notificationID: payload.notificationId,
            actionTokens: actions.map(\.identifier)
        )
        remoteNotificationCategories[categoryID] = UNNotificationCategory(
            identifier: categoryID,
            actions: actions,
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        while remoteNotificationCategories.count > 129,
              let staleID = remoteNotificationCategories.keys.first(where: { $0 != "bridgey.android.notification" }) {
            remoteNotificationCategories.removeValue(forKey: staleID)
        }
        UNUserNotificationCenter.current().setNotificationCategories(Set(remoteNotificationCategories.values))
        return categoryID
    }

    private func dismissAndroidNotification(_ notificationID: String, deviceID: String) {
        guard case let .connected(connectedDeviceID, _) = state,
              connectedDeviceID == deviceID,
              let current = session,
              current.remoteDeviceID == deviceID,
              isFeatureAvailable(.notifications),
              !notificationID.isEmpty,
              notificationID.count <= 512,
              let plaintext = try? JSONEncoder().encode(NotificationReferencePayload(notificationId: notificationID)),
              let encrypted = try? encrypt(plaintext, key: current.pairingKey!) else { return }
        current.send(PairingMessage(
            kind: "notifications.dismiss",
            sessionId: current.id,
            messageId: UUID().uuidString.lowercased(),
            nonce: encrypted.nonce,
            ciphertext: encrypted.ciphertext
        ))
        diagnostics.record(category: "notification", event: "dismiss_sent")
    }

    private func performAndroidNotificationAction(
        _ notificationID: String,
        deviceID: String,
        actionToken: String,
        replyText: String?
    ) {
        guard case let .connected(connectedDeviceID, _) = state,
              connectedDeviceID == deviceID,
              let current = session,
              current.remoteDeviceID == deviceID,
              isFeatureAvailable(.notifications),
              !notificationID.isEmpty,
              notificationID.count <= 512,
              actionToken.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              (replyText?.count ?? 0) <= 4_096,
              let plaintext = try? JSONEncoder().encode(NotificationActionCommandPayload(
                notificationId: notificationID,
                actionToken: actionToken,
                replyText: replyText
              )),
              let encrypted = try? encrypt(plaintext, key: current.pairingKey!) else { return }
        current.send(PairingMessage(
            kind: "notifications.action",
            sessionId: current.id,
            messageId: UUID().uuidString.lowercased(),
            nonce: encrypted.nonce,
            ciphertext: encrypted.ciphertext
        ))
        diagnostics.record(category: "notification", event: replyText == nil ? "action_sent" : "reply_sent")
    }

    private func receiveNotificationReference(_ message: PairingMessage, in current: Session) throws -> NotificationReferencePayload? {
        guard case .connected = state,
              message.sessionId == current.id,
              let messageID = message.messageId,
              current.acceptMessageID(messageID),
              let nonce = message.nonce,
              let ciphertext = message.ciphertext,
              let plaintext = try? decrypt(nonce: nonce, ciphertext: ciphertext, key: current.pairingKey!),
              let payload = try? JSONDecoder().decode(NotificationReferencePayload.self, from: plaintext),
              !payload.notificationId.isEmpty,
              payload.notificationId.count <= 512 else {
            throw PairingError.invalidMessage
        }
        return payload
    }

    private func removeCallCard(_ notificationID: String, deviceID: String) {
        if activeRemoteCalls.remove(notificationID: notificationID, deviceID: deviceID) != nil {
            let identity = callOverlayIdentity(notificationID, deviceID: deviceID)
            hiddenCallOverlayIdentities.remove(identity)
            audibleCallIdentities.remove(identity)
            publishRemoteCall()
        }
    }

    private func removeRemoteNotification(_ notificationID: String, deviceID: String) {
        removeCallCard(notificationID, deviceID: deviceID)
        let identifier = remoteNotificationRequestIdentifier(deviceID: deviceID, notificationID: notificationID)
        alertedNotificationIdentifiers.remove(identifier)
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        diagnostics.record(category: "notification", event: "removed_remotely")
    }

    private func clearRemoteCall() {
        mediaController.callChanged(active: false)
        let calls = activeRemoteCalls.removeAll()
        remoteCall = nil
        hiddenCallOverlayIdentities.removeAll()
        audibleCallIdentities.removeAll()
        guard !calls.isEmpty else { return }
        callOverlayWindow.hide()
        let identifiers = calls.map {
            remoteNotificationRequestIdentifier(deviceID: $0.deviceID, notificationID: $0.notificationID)
        }
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }

    private func callOverlayIdentity(_ notificationID: String, deviceID: String) -> String {
        "\(deviceID)\u{0}\(notificationID)"
    }

    private func saveTrust(_ current: Session) {
        guard let identityKey = current.remoteIdentityKey else { return }
        if trustRegistry.remember(
            deviceID: current.remoteDeviceID,
            name: current.peerName,
            identityKey: identityKey
        ) {
            trustedDeviceIDs.insert(current.remoteDeviceID)
            discovery?.updateTrustedDevices(trustRegistry.devices)
        }
    }

}

final class Session {
    let connection: NWConnection?
    let bluetooth: BluetoothTransport?
    let relay: RelayConfiguration?
    // The background file sender also consults the session grant.
    private let relayLock = NSLock()
    private var relayGrant = false
    private var binaryGrant = false
    var binaryFiles: Bool {
        get { relayLock.withLock { binaryGrant } }
        set { relayLock.withLock { binaryGrant = newValue } }
    }
    var extendedRelay: Bool { relayLock.withLock { relayGrant } }

    func updateRelayAccess(_ update: FeatureStatePayload) -> Bool {
        guard relay != nil else { return false }
        let allowed = update.version == 1 && update.features[RelayConfiguration.extendedFlag] == true
        return relayLock.withLock {
            guard allowed != relayGrant else { return false }
            relayGrant = allowed
            return true
        }
    }

    func allowsRelayFeature(_ feature: BridgeyFeature) -> Bool {
        (extendedRelay ? BluetoothListener.features : RelayConfiguration.features).contains(feature)
    }

    func allowsRelayMessage(_ kind: String) -> Bool {
        (extendedRelay ? BluetoothListener.kinds : RelayConfiguration.kinds).contains(kind)
    }

    var peerName: String
    var peerSharesCallStatus = false
    var invitationID: String?
    var returningPeer: String?
    var automaticLANPeer: DiscoveredPeer?
    var addressRetry: DiscoveredPeer?
    var selection: NearbySelection?
    var channel: PrivateChannel?
    var localTag = ""
    var remoteTag: String?
    var remoteDeviceID = ""
    var remoteIdentityKey: String?
    var initiatedLocally = false
    var localEphemeralKey = ""
    var remoteEphemeralKey = ""
    var id = ""
    var legacy07 = false
    private var legacyKey: P256.KeyAgreement.PrivateKey?
    private var offer: HybridHandshake.Offer?

    func sendOffer() throws {
        guard initiatedLocally, offer == nil, channel == nil else { throw PairingError.invalidMessage }
        if legacy07 {
            guard legacyKey == nil, returningPeer != nil, relay == nil, bluetooth == nil,
                  invitationID == nil else { throw PairingError.invalidMessage }
            let key = P256.KeyAgreement.PrivateKey()
            legacyKey = key
            localEphemeralKey = key.publicKey.x963Representation.base64EncodedString()
            send(PairingMessage(kind: "pairing.offer", sessionId: id, publicKey: localEphemeralKey))
            return
        }
        let pending = try HybridHandshake.Offer()
        offer = pending
        localEphemeralKey = pending.wire
        send(PairingMessage(kind: "pairing.offer", sessionId: id, publicKey: pending.wire))
    }

    func acceptShare(_ wire: String) throws {
        guard channel == nil else { throw PairingError.invalidMessage }
        let material: HybridHandshake.Material
        if legacy07 {
            guard initiatedLocally, let key = legacyKey else { throw PairingError.invalidMessage }
            legacyKey = nil
            material = try legacyMaterial07(privateKey: key, remoteKey: wire, sessionID: id)
        } else if initiatedLocally {
            guard let pending = offer else { throw PairingError.invalidMessage }
            offer = nil
            material = try pending.finish(answer: wire, sessionID: id)
        } else {
            let response = try HybridHandshake.respond(to: wire, sessionID: id)
            localEphemeralKey = response.wire
            material = response.material
            send(PairingMessage(kind: "pairing.answer", sessionId: id, publicKey: response.wire))
        }
        remoteEphemeralKey = wire
        code = material.code
        pairingKey = material.key
        channel = PrivateChannel(sessionKey: material.key, initiator: initiatedLocally)
    }

    func transcript() -> Data {
        if legacy07 {
            return Data(["bridgey-auth-v2", id, localTag, remoteTag!, localEphemeralKey, remoteEphemeralKey]
                .joined(separator: "\0").utf8)
        }
        return initiatedLocally
            ? HybridHandshake.transcript(id, localTag, remoteTag!, localEphemeralKey, remoteEphemeralKey)
            : HybridHandshake.transcript(id, remoteTag!, localTag, remoteEphemeralKey, localEphemeralKey)
    }

    var code: String?
    var pairingKey: Data?
    var localConfirmed = false
    var remoteConfirmed = false
    var lastReceivedAt = Date()
    var heartbeatSupported = false
    var onMessage: ((PairingMessage) -> Void)?
    var onFailure: (() -> Void)?
    private var buffer = Data()
    private var seenMessageIDs = Set<String>()
    var quickSequence = QuickRequestSequence()

    init(connection: NWConnection, peerName: String, relay: RelayConfiguration? = nil) {
        self.relay = relay
        self.bluetooth = nil
        self.connection = connection
        self.peerName = peerName
    }

    init(bluetooth: BluetoothTransport) {
        self.bluetooth = bluetooth
        self.connection = nil
        self.relay = nil
        self.peerName = "Android"
    }

    var awaitingLANIntro: Bool {
        !initiatedLocally && bluetooth == nil && relay == nil && remoteTag == nil && invitationID == nil
    }

    // QR and background reconnects share the same listener. Only the encrypted
    // intro distinguishes them. Reject just this socket, not the displayed code.
    func acceptIncomingIntro(_ id: String?, invitation: LocalInvitation?,
                             addresses: () -> [String] = LocalInvitation.localAddresses) -> Bool {
        guard LocalInvitation.allowsOffer(id, invitation: invitation, addresses: addresses) else {
            close()
            return false
        }
        if invitation != nil { invitationID = id }
        return true
    }

    func sendHeartbeat() {
        send(PairingMessage(kind: "heartbeat.ping", sessionId: id, messageId: UUID().uuidString.lowercased()))
    }

    private func encode(_ message: PairingMessage) throws -> Data {
        if relay != nil && !allowsRelayMessage(message.kind) { throw PairingError.invalidMessage }
        if message.block != nil {
            guard let channel else { throw PairingError.invalidMessage }
            return try channel.seal(BlockFrame.encode(message))
        }
        let data = try JSONEncoder().encode(message)
        if let channel { return try channel.seal(data) }
        guard message.kind == "pairing.offer" || message.kind == "pairing.answer" else {
            throw PairingError.invalidMessage
        }
        return try relay?.seal(data) ?? data
    }

    private func enqueueBluetooth(_ message: PairingMessage, on link: BluetoothTransport) -> Bool {
        guard BluetoothListener.kinds.contains(message.kind), let encoded = try? encode(message),
              encoded.count <= PrivateChannel.wireLimit else { return false }
        let bytes = encoded + Data([0x0A])
        DispatchQueue.main.async { link.send(bytes) }
        return true
    }

    func send(_ message: PairingMessage) {
        if let bluetooth {
            _ = enqueueBluetooth(message, on: bluetooth)
            return
        }
        guard let encoded = try? encode(message) else { return }
        connection?.send(content: encoded + Data([0x0A]), completion: .contentProcessed { error in
            if error != nil { NSLog("TRANSPORT send failed") }
        })
    }

    func sendFileChunk(_ message: PairingMessage) -> Bool {
        guard message.kind == "files.chunk", relay == nil || extendedRelay else { return false }
        // L2CAP has no contentProcessed callback. The sender waits for the
        // receiver's chunk acknowledgement before reading another block.
        if let bluetooth { return enqueueBluetooth(message, on: bluetooth) }
        guard let connection, let encoded = try? encode(message) else { return false }
        let semaphore = DispatchSemaphore(value: 0)
        var succeeded = false
        connection.send(content: encoded + Data([0x0A]), completion: .contentProcessed { error in
            succeeded = error == nil
            if error != nil { NSLog("TRANSPORT send failed") }
            semaphore.signal()
        })
        return semaphore.wait(timeout: .now() + 15) == .success && succeeded
    }

    func receive() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, complete, error in
            DispatchQueue.main.async {
                guard let self else { return }
                if let data, !self.consume(data) { return }
                if complete || error != nil { self.onFailure?() } else { self.receive() }
            }
        }
    }

    func consume(_ data: Data) -> Bool {
        buffer.append(data)
        let limit = PrivateChannel.wireLimit
        do {
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[..<newline])
                buffer.removeSubrange(...newline)
                guard line.count <= limit else { throw PairingError.invalidMessage }
                let frame = try channel?.open(line) ?? relay?.open(line) ?? line
                let message = try channel == nil ? decodeProtocolMessage(frame) : BlockFrame.decode(frame)
                lastReceivedAt = Date()
                onMessage?(message)
            }
            guard buffer.count <= limit else { throw PairingError.invalidMessage }
            return true
        } catch {
            close()
            onFailure?()
            return false
        }
    }

    func close() {
        offer = nil
        connection?.cancel()
        bluetooth?.close()
    }

    func acceptMessageID(_ id: String) -> Bool {
        guard seenMessageIDs.insert(id).inserted else { return false }
        if seenMessageIDs.count > 256 { seenMessageIDs.remove(seenMessageIDs.first!) }
        return true
    }
}

struct PairingMessage: Codable {
    let kind: String
    let sessionId: String
    var deviceId: String? = nil
    var deviceName: String? = nil
    var publicKey: String? = nil
    var identityKey: String? = nil
    var proof: String? = nil
    var signature: String? = nil
    var messageId: String? = nil
    var nonce: String? = nil
    var ciphertext: String? = nil
    var transferId: String? = nil
    var sequence: Int64? = nil
    var manualPairing: Bool? = nil
    var block: Data? = nil
    var touch: String? = nil
}

enum PairingError: Error { case invalidMessage, cancelled }

final class FileCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isCancelled: Bool { lock.withLock { value } }
    func cancel() { lock.withLock { value = true } }
}

final class OutgoingFileTransfer {
    private static let chunkSize = 24 * 1024
    private static let acknowledgementWindow: Int64 = 64
    let transferID = UUID().uuidString.lowercased()
    let displayName: String
    let offer: FileOfferPayload
    private let url: URL
    private let lock = NSLock()
    private var cancelled = false
    private let acknowledgement = NSCondition()
    private(set) var started = false
    private var acknowledgedSequence: Int64 = -1
    private var submittedSequence: Int64 = -1
    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock { cancelled = true }
        acknowledgement.lock()
        acknowledgement.broadcast()
        acknowledgement.unlock()
    }

    func acknowledge(sequence: Int64) {
        acknowledgement.lock()
        if sequence <= submittedSequence { acknowledgedSequence = max(acknowledgedSequence, sequence) }
        acknowledgement.broadcast()
        acknowledgement.unlock()
    }

    private func waitForAcknowledgement(sequence: Int64, timeout: TimeInterval = 10) throws {
        acknowledgement.lock()
        defer { acknowledgement.unlock() }
        let deadline = Date().addingTimeInterval(timeout)
        while acknowledgedSequence < sequence && !isCancelled {
            if !acknowledgement.wait(until: deadline) { throw PairingError.invalidMessage }
        }
        if isCancelled { throw PairingError.cancelled }
    }

    init(url: URL, cancellation: FileCancellationToken) throws {
        self.url = url
        displayName = url.lastPathComponent
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
        let size = Int64(values.fileSize ?? -1)
        guard size >= 0, size <= 10 * 1024 * 1024 * 1024 else { throw PairingError.invalidMessage }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while let data = try handle.read(upToCount: 256 * 1024), !data.isEmpty {
            guard !cancellation.isCancelled else { throw PairingError.cancelled }
            digest.update(data: data)
        }
        offer = FileOfferPayload(
            transferId: transferID,
            name: displayName,
            mimeType: values.contentType?.preferredMIMEType ?? "application/octet-stream",
            size: size,
            sha256: Data(digest.finalize()).base64EncodedString()
        )
    }

    func send(
        through session: Session,
        key: Data,
        status: @escaping @MainActor (String) -> Void,
        completion: @escaping @MainActor (Result<PairingMessage, Error>) -> Void
    ) {
        started = true
        let bluetooth = session.bluetooth != nil
        let binary = session.binaryFiles
        let chunkSize = bluetooth ? BluetoothListener.fileChunkSize : (binary ? BlockFrame.maximum : Self.chunkSize)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let handle = try FileHandle(forReadingFrom: self.url)
                defer { try? handle.close() }
                var sent: Int64 = 0
                var sequence: Int64 = 0
                let progress = MacTransferProgress(totalBytes: self.offer.size)
                while let chunk = try handle.read(upToCount: chunkSize), !chunk.isEmpty {
                    guard !self.isCancelled else { throw PairingError.cancelled }
                    let sealed = binary ? nil : try Self.encrypt(chunk, key: key)
                    self.acknowledgement.withLock { self.submittedSequence = sequence }
                    guard session.sendFileChunk(PairingMessage(
                        kind: "files.chunk",
                        sessionId: session.id,
                        messageId: UUID().uuidString.lowercased(),
                        nonce: sealed?.nonce,
                        ciphertext: sealed?.ciphertext,
                        transferId: self.transferID,
                        sequence: sequence,
                        block: binary ? chunk : nil
                    )) else { throw PairingError.invalidMessage }
                    if bluetooth {
                        try self.waitForAcknowledgement(sequence: sequence, timeout: BluetoothListener.fileTimeout)
                    } else if sequence >= Self.acknowledgementWindow - 1 {
                        try self.waitForAcknowledgement(sequence: sequence - (Self.acknowledgementWindow - 1))
                    }
                    sequence += 1
                    sent += Int64(chunk.count)
                    if let detail = progress.status(transferred: sent) {
                        DispatchQueue.main.async { status("Sending \(self.displayName): \(detail)") }
                    }
                }
                if !bluetooth && sequence > 0 { try self.waitForAcknowledgement(sequence: sequence - 1) }
                guard !self.isCancelled else { throw PairingError.cancelled }
                let completionData = try JSONEncoder().encode(FileCompletePayload(
                    transferId: self.transferID,
                    sha256: self.offer.sha256
                ))
                let sealed = try Self.encrypt(completionData, key: key)
                let message = PairingMessage(
                    kind: "files.complete",
                    sessionId: session.id,
                    messageId: UUID().uuidString.lowercased(),
                    nonce: sealed.nonce,
                    ciphertext: sealed.ciphertext
                )
                guard !self.isCancelled else { throw PairingError.cancelled }
                DispatchQueue.main.async { status("Verifying \(self.displayName) on Android…") }
                DispatchQueue.main.async { completion(.success(message)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    private static func encrypt(_ plaintext: Data, key: Data) throws -> (nonce: String, ciphertext: String) {
        let sealed = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key))
        return (Data(sealed.nonce).base64EncodedString(), (sealed.ciphertext + sealed.tag).base64EncodedString())
    }
}

private final class MacTransferProgress {
    private let totalBytes: Int64
    private var lastAt = ProcessInfo.processInfo.systemUptime
    private var lastBytes: Int64 = 0
    private var smoothed = 0.0

    init(totalBytes: Int64) { self.totalBytes = totalBytes }

    func status(transferred: Int64, force: Bool = false) -> String? {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastAt
        if !force && elapsed < 0.25 && transferred < totalBytes { return nil }
        if elapsed > 0 {
            let sample = Double(max(0, transferred - lastBytes)) / elapsed
            smoothed = smoothed == 0 ? sample : smoothed * 0.7 + sample * 0.3
        }
        lastAt = now
        lastBytes = transferred
        let percent = totalBytes == 0 ? 100 : min(100, Int(transferred * 100 / totalBytes))
        let remaining = max(0, totalBytes - transferred)
        let eta: String
        if smoothed >= 1 && remaining > 0 {
            let seconds = Int64(Double(remaining) / smoothed)
            eta = seconds < 60 ? "\(max(1, seconds)) sec" : "\(seconds / 60) min \(seconds % 60) sec"
        } else { eta = "calculating…" }
        return "\(percent)% · \(ByteCountFormatter.string(fromByteCount: transferred, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)) · \(ByteCountFormatter.string(fromByteCount: Int64(smoothed), countStyle: .file))/s · \(eta) left"
    }
}

final class IncomingFileTransfer {
    let displayName: String
    let expectedSize: Int64
    private let expectedHash: String
    private let partialURL: URL
    private let finalURL: URL
    private let handle: FileHandle
    private let directoryAccess: ReceiveDirectoryAccess
    private var hasher = SHA256()
    private(set) var receivedSize: Int64 = 0
    private var nextSequence: Int64 = 0
    private var lastProgressAt = ProcessInfo.processInfo.systemUptime
    private var lastProgressBytes: Int64 = 0
    private var smoothedBytesPerSecond = 0.0

    init(offer: FileOfferPayload, directoryAccess: ReceiveDirectoryAccess) throws {
        expectedSize = offer.size
        expectedHash = offer.sha256
        self.directoryAccess = directoryAccess
        let sanitized = Self.sanitize(offer.name)
        displayName = sanitized
        let directory = directoryAccess.url
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        finalURL = Self.uniqueURL(directory.appendingPathComponent(sanitized))
        partialURL = finalURL.appendingPathExtension("bridgey-part")
        FileManager.default.createFile(atPath: partialURL.path, contents: nil)
        handle = try FileHandle(forWritingTo: partialURL)
    }

    func append(_ data: Data, sequence: Int64) throws {
        guard sequence == nextSequence,
              (1...BlockFrame.maximum).contains(data.count),
              receivedSize + Int64(data.count) <= expectedSize else { throw PairingError.invalidMessage }
        try handle.write(contentsOf: data)
        hasher.update(data: data)
        receivedSize += Int64(data.count)
        nextSequence += 1
    }

    func finish(expectedHash completionHash: String) throws -> URL {
        try handle.close()
        let actual = Data(hasher.finalize()).base64EncodedString()
        guard receivedSize == expectedSize,
              completionHash == expectedHash,
              actual == expectedHash else {
            try? FileManager.default.removeItem(at: partialURL)
            throw PairingError.invalidMessage
        }
        try FileManager.default.moveItem(at: partialURL, to: finalURL)
        return finalURL
    }

    func progressStatus(force: Bool = false) -> String? {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastProgressAt
        if !force && elapsed < 0.25 && receivedSize < expectedSize { return nil }
        if elapsed > 0 {
            let sample = Double(max(0, receivedSize - lastProgressBytes)) / elapsed
            smoothedBytesPerSecond = smoothedBytesPerSecond == 0 ? sample : smoothedBytesPerSecond * 0.7 + sample * 0.3
        }
        lastProgressAt = now
        lastProgressBytes = receivedSize
        let percent = expectedSize == 0 ? 100 : min(100, Int(receivedSize * 100 / expectedSize))
        let remaining = max(0, expectedSize - receivedSize)
        let eta = smoothedBytesPerSecond >= 1 && remaining > 0
            ? Self.formatDuration(Int64(Double(remaining) / smoothedBytesPerSecond))
            : "calculating…"
        return "\(percent)% · \(Self.formatBytes(receivedSize)) / \(Self.formatBytes(expectedSize)) · \(Self.formatBytes(Int64(smoothedBytesPerSecond)))/s · \(eta) left"
    }

    func cancel() {
        try? handle.close()
        try? FileManager.default.removeItem(at: partialURL)
    }

    private static func sanitize(_ name: String) -> String {
        let leaf = (name as NSString).lastPathComponent
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
        return String(leaf.prefix(255)).isEmpty ? "file" : String(leaf.prefix(255))
    }

    private static func uniqueURL(_ requested: URL) -> URL {
        guard FileManager.default.fileExists(atPath: requested.path) else { return requested }
        let extensionPart = requested.pathExtension
        let stem = requested.deletingPathExtension().lastPathComponent
        for number in 2...10_000 {
            let name = extensionPart.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(extensionPart)"
            let candidate = requested.deletingLastPathComponent().appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        return requested.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
    }

    private static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private static func formatDuration(_ seconds: Int64) -> String {
        if seconds < 1 { return "<1 sec" }
        if seconds < 60 { return "\(seconds) sec" }
        if seconds < 3_600 { return "\(seconds / 60) min \(seconds % 60) sec" }
        return "\(seconds / 3_600) h \((seconds % 3_600) / 60) min"
    }
}

final class MacIdentity {
    private let service = "dev.bridgey.identity"
    private let account = "p256-signing-v1"
    private let key: P256.Signing.PrivateKey

    init() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data,
           let stored = try? P256.Signing.PrivateKey(rawRepresentation: data) {
            key = stored
        } else {
            let generated = P256.Signing.PrivateKey()
            key = generated
            let add: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                kSecValueData as String: generated.rawRepresentation,
            ]
            SecItemDelete(query as CFDictionary)
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    var publicKey: String { key.publicKey.x963Representation.base64EncodedString() }

    func sign(_ data: Data) -> String {
        (try? key.signature(for: data).derRepresentation.base64EncodedString()) ?? ""
    }
}
