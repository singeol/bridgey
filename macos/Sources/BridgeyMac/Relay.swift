import CryptoKit
import Foundation
import Network
import Security
import SwiftUI

enum RelaySetupResult {
    case accepted, alreadyConfigured, declined

    init(response: Data, request: String) {
        if response == Data("relay1:\(request):yes".utf8) { self = .accepted }
        else if response == Data("relay1:\(request):configured".utf8) { self = .alreadyConfigured }
        else { self = .declined }
    }
}

struct RelayConfiguration: Codable, Equatable {
    let peer: String
    let host: String
    private let access: String
    private let key: Data

    static func parseSetupCode(_ code: String) -> (host: String, access: String)? {
        let parts = code.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: ":")
        guard parts.count == 3, parts[0] == "bridgey1", parts[1].utf8.count <= 253,
              parts[1].range(of: #"\A([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}\z"#, options: .regularExpression) != nil,
              !parts[1].hasSuffix(".local"), !parts[1].hasSuffix(".localhost"),
              parts[2].range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil else { return nil }
        return (parts[1], parts[2])
    }

    init?(code: String, peer: String) {
        guard let parsed = Self.parseSetupCode(code) else { return nil }
        self.peer = peer
        host = parsed.host
        access = parsed.access
        // Generated on the Mac. This key is never part of the server access code.
        key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    var hello: Data { Data("BRIDGEY1 M \(access)\n".utf8) }
    var invitation: Data { Data("bridgey1:\(host):\(access):\(key.base64EncodedString())".utf8) }

    // Protect even the native protocol headers and device names from the relay.
    func seal(_ frame: Data) throws -> Data {
        guard frame.count <= maximumProtocolFrameBytes else { throw PairingError.invalidMessage }
        let box = try AES.GCM.seal(frame, using: SymmetricKey(data: key))
        guard let combined = box.combined else { throw PairingError.invalidMessage }
        return combined.base64EncodedData()
    }

    func open(_ line: Data) throws -> Data {
        guard let raw = Data(base64Encoded: line) else { throw PairingError.invalidMessage }
        return try AES.GCM.open(AES.GCM.SealedBox(combined: raw), using: SymmetricKey(data: key))
    }

    static let extendedFlag = "relay_extended"
    static let kinds: Set<String> = [
        "pairing.offer", "pairing.answer", "pairing.intro", "pairing.confirm", "pairing.cancel",
        "heartbeat.ping", "heartbeat.pong", "features.update", "battery.update",
        "clipboard.rich", "clipboard.update", "clipboard.ack", "clipboard.rejected",
        "ping.request", "ping.ack"
    ]
    static let features: Set<BridgeyFeature> = [.battery, .clipboard, .ping]
}

enum RelayStorage {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "dev.bridgey.mac.relay",
        kSecAttrAccount as String: "private-pair-v1"
    ]

    static func load() -> RelayConfiguration? {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(RelayConfiguration.self, from: data)
    }

    static func save(_ value: RelayConfiguration?) -> Bool {
        guard let value else {
            let result = SecItemDelete(query as CFDictionary)
            return result == errSecSuccess || result == errSecItemNotFound
        }
        guard let data = try? JSONEncoder().encode(value) else { return false }
        let update = [kSecValueData as String: data] as CFDictionary
        let status = SecItemUpdate(query as CFDictionary, update)
        guard status == errSecItemNotFound else { return status == errSecSuccess }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

// A relay connection stays separate from the live session until the other
// device appears. Bonjour and local pairing continue during the entire wait.
@MainActor
final class RelayDialer {
    private var pending: NWConnection?
    private var timer: DispatchWorkItem?

    func stop() {
        timer?.cancel()
        timer = nil
        pending?.cancel()
        pending = nil
    }

    func wait(for config: RelayConfiguration, onMatched: @escaping (NWConnection) -> Void) {
        guard pending == nil else { return }
        let conn = NWConnection(host: NWEndpoint.Host(config.host), port: 443, using: .tls)
        pending = conn
        let limit = DispatchWorkItem { [weak self, weak conn] in
            if let conn, self?.pending === conn { self?.stop() }
        }
        timer = limit
        DispatchQueue.main.asyncAfter(deadline: .now() + 40, execute: limit)
        conn.stateUpdateHandler = { [weak self, weak conn] state in
            DispatchQueue.main.async {
                guard let self, let conn, self.pending === conn else { return }
                switch state {
                case .ready: self.authenticate(conn, config: config, onMatched: onMatched)
                case .failed, .cancelled: self.stop()
                default: break
                }
            }
        }
        conn.start(queue: .main)
    }

    private func authenticate(_ conn: NWConnection, config: RelayConfiguration,
                              onMatched: @escaping (NWConnection) -> Void) {
        conn.send(content: config.hello, completion: .contentProcessed { [weak self, weak conn] error in
            DispatchQueue.main.async {
                guard let self, let conn, self.pending === conn else { return }
                guard error == nil else { self.stop(); return }
                conn.receive(minimumIncompleteLength: 3, maximumLength: 3) { [weak self, weak conn] data, _, _, err in
                    DispatchQueue.main.async {
                        guard let self, let conn, self.pending === conn else { return }
                        guard err == nil, data == Data("OK\n".utf8) else { self.stop(); return }
                        self.timer?.cancel()
                        self.timer = nil
                        self.pending = nil
                        onMatched(conn)
                    }
                }
            }
        })
    }
}

struct RelayCodeField: View {
    @Binding var code: String
    @Binding var invalid: Bool
    @FocusState private var focused: Bool

    private var outline: Color {
        if invalid { return .red }
        return focused ? .accentColor : .primary.opacity(0.42)
    }

    var body: some View {
        let label = L10n.text("ui.relay_code", fallback: "Setup code from your server")
        VStack(alignment: .leading, spacing: 6) {
            Text(label).fontWeight(.medium)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "key.fill")
                        .foregroundStyle(focused ? Color.accentColor : .secondary)
                        .accessibilityHidden(true)
                    SecureField(label, text: Binding(
                        get: { code },
                        set: { code = $0; invalid = false }
                    ), prompt: Text(verbatim: "bridgey1:…"))
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .accessibilityLabel(Text(label))
                        .accessibilityIdentifier("relay.setup.code")
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(outline, lineWidth: focused || invalid ? 2 : 1)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .onTapGesture { focused = true }

                Button(action: paste) {
                    Label(L10n.text("ui.relay_paste", fallback: "Paste"), systemImage: "doc.on.clipboard")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .fixedSize()
                .accessibilityIdentifier("relay.setup.paste")
            }
        }
        .padding(.vertical, 4)
    }

    private func paste() {
        focused = true
        // Only read the pasteboard on an explicit click. Pasting never sends a request.
        guard let value = NSPasteboard.general.string(forType: .string),
              let validated = Self.setupCode(from: value) else {
            invalid = true
            return
        }
        code = validated
        invalid = false
    }

    nonisolated static func setupCode(from value: String) -> String? {
        guard value.utf8.count <= 512 else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return RelayConfiguration.parseSetupCode(trimmed) == nil ? nil : trimmed
    }
}

struct RelaySetup: View {
    @ObservedObject var pairing: PairingCoordinator
    let peer: String
    @State private var code = ""
    @State private var invalid = false

    var body: some View {
        if let configured = pairing.relay {
            if configured.peer == peer {
                LabeledContent("Relay", value: configured.host)
                Text(pairing.extendedRelayActive
                     ? L10n.text("ui.relay_extended_active", fallback: "Extended relay is active for this Mac.")
                     : L10n.text("ui.relay_extended_hint", fallback: "To allow more features over the internet, open the paired Mac in Bridgey settings on Android."))
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                if let status = pairing.relayStatus { Text(status).font(.caption) }
                Button(L10n.text("ui.relay_remove", fallback: "Remove relay"), role: .destructive) {
                    pairing.removeRelay()
                }
            }
        } else if case .connected(let id, _) = pairing.state, id == peer, !pairing.usingBluetooth {
            DisclosureGroup(L10n.text("ui.relay_custom", fallback: "Use my own relay")) {
                Text(L10n.text("ui.relay_explain", fallback: "When direct access fails, use this server for clipboard, battery and Ping. Confirm on your phone."))
                    .font(.caption).fixedSize(horizontal: false, vertical: true)
                RelayCodeField(code: $code, invalid: $invalid)
                    .disabled(pairing.waitingRelayApproval)
                    .onSubmit { offer() }
                Button(L10n.text("ui.relay_send", fallback: "Send to phone")) { offer() }
                    .buttonStyle(.borderedProminent)
                    .disabled(code.isEmpty || invalid || pairing.waitingRelayApproval)
                if invalid {
                    Text(L10n.text("ui.relay_invalid", fallback: "Check the setup code and local connection.")).foregroundStyle(.red)
                }
                if pairing.waitingRelayApproval {
                    ProgressView().controlSize(.small)
                }
                if let status = pairing.relayStatus { Text(status).font(.caption) }
            }
        }
    }

    private func offer() {
        guard !code.isEmpty, !invalid, !pairing.waitingRelayApproval else { return }
        invalid = !pairing.offerRelay(code: code, to: peer)
        if !invalid { code = "" }
    }
}
