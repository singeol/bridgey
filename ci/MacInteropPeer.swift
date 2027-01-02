import CoreGraphics
import CryptoKit
import Foundation
import Network

// Headless peer for MacInteropTest. Exercise the app's actual Session framing
// and network callbacks without starting the app, Keychain or Bonjour.
@main
final class MacInteropPeer {
    enum Scenario: String {
        case mac07, phone07, lanFiles, mac, reverse, qr, qrRetry, relay, relayExtended, capabilities, bluetoothFiles, bluetoothActions
        var usesRelay: Bool { self == .relay || self == .relayExtended }
        var bluetooth: Bool { self == .bluetoothFiles || self == .bluetoothActions }
    }
    let scenario: Scenario
    let phonePort: NWEndpoint.Port
    var listener: NWListener?
    var active: Session?
    var reconnecting = false
    var invitation: LocalInvitation?
    let issuedAt = ProcessInfo.processInfo.systemUptime
    var relay: RelayConfiguration?
    let qrHosts = ["192.168.10.2", "10.0.0.3"]

    init(_ scenario: Scenario, port: NWEndpoint.Port) {
        self.scenario = scenario
        phonePort = port
    }

    static func main() {
        let args = CommandLine.arguments
        guard args.count == 3, let scenario = Scenario(rawValue: args[1]),
              let port = NWEndpoint.Port(args[2]) else { fail("arguments") }
        let peer = MacInteropPeer(scenario, port: port)
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { fail("timeout") }
        DispatchQueue.main.async { peer.start() }
        dispatchMain()
    }

    static func fail(_ stage: String) -> Never {
        FileHandle.standardError.write(Data("Mac interop failed at \(stage)\n".utf8))
        exit(1)
    }

    // Only the parent JVM reads this pipe. Never log the invitation or key.
    func publish(_ value: String) {
        FileHandle.standardOutput.write(Data((value + "\n").utf8))
    }

    func start() {
        if scenario == .capabilities {
            publish(BluetoothListener.servicePrefix + "00a3")
            publish(BluetoothListener.features.map(\.rawValue).sorted().joined(separator: ","))
            publish(BluetoothListener.kinds.sorted().joined(separator: ","))
            publish(RelayConfiguration.features.map(\.rawValue).sorted().joined(separator: ","))
            publish(RelayConfiguration.kinds.sorted().joined(separator: ","))
            exit(0)
        }
        if scenario == .mac07 { listen(); return }
        if scenario == .qr || scenario == .qrRetry {
            // Pass the actual QR pixels, not the underlying URL, to ZXing.
            invitation = LocalInvitation(addresses: qrHosts, now: issuedAt)
            guard let image = invitation?.image, image.width == image.height,
                  let context = CGContext(data: nil, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
            else { Self.fail("QR rendering") }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard let pixels = context.data else { Self.fail("QR pixels") }
            publish(Data(bytes: pixels, count: image.width * image.height).base64EncodedString())
            listen()
        } else {
            if scenario.usesRelay {
                let code = "bridgey1:relay.example.org:" + String(repeating: "a", count: 64)
                guard let config = RelayConfiguration(code: code, peer: "phone") else { Self.fail("relay profile") }
                relay = config
                publish(String(decoding: config.invitation, as: UTF8.self))
            }
            dial()
        }
    }

    func dial() {
        connect(NWConnection(host: "127.0.0.1", port: phonePort, using: .tcp), outgoing: true)
    }

    func listen() {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let server = try? NWListener(using: parameters) else { Self.fail("listen") }
        listener = server
        server.stateUpdateHandler = { [weak server] state in
            if case .ready = state, let port = server?.port { self.publish(String(port.rawValue)) }
            if case .failed = state { Self.fail("listener") }
        }
        server.newConnectionHandler = { connection in
            guard self.active == nil else { Self.fail("previous connection still active") }
            if self.scenario != .qrRetry || self.reconnecting { self.listener?.cancel() }
            self.connect(connection, outgoing: false)
        }
        server.start(queue: .main)
    }

    func disconnected() {
        if scenario == .mac07 || scenario == .phone07 || scenario == .lanFiles || reconnecting || scenario == .qr || scenario.usesRelay || scenario.bluetooth { exit(0) }
        reconnecting = true
        let phone = DiscoveredPeer(serviceName: "test", deviceIDHint: "phone", deviceNameHint: "Phone",
                                   platformHint: "android", protocolVersionHint: 3, host: "phone.local.", port: 42458)
        // Simulate fresh Bonjour results (or a missing phone advertisement).
        // Real traffic stays on loopback, even if a LAN device has this name.
        let peers = scenario == .mac ? [phone] : []
        if LANReconnect.candidate(peers, localID: "mac", trusted: ["phone"], target: "phone") != nil {
            dial()
        } else {
            listen()
        }
    }

    func connect(_ connection: NWConnection, outgoing: Bool) {
        let files = scenario == .lanFiles || scenario == .bluetoothFiles || scenario == .relayExtended ? BluetoothFilePeer() : nil
        let actions = scenario == .bluetoothActions || scenario == .relayExtended ? BluetoothActionPeer() : nil
        let session = scenario.bluetooth ? Session(bluetooth: LoopbackBluetooth(connection))
                                         : Session(connection: connection, peerName: "Test", relay: relay)
        active = session
        session.initiatedLocally = outgoing
        if scenario == .phone07 {
            session.returningPeer = "phone"
            session.legacy07 = true
        }
        var assembly = VideoUnit.Assembly()
        var viewer = ViewerPause()
        session.binaryFiles = true
        var finished = false
        var controlID: String?
        var nextCommand = 1
        session.onFailure = { [weak session] in
            guard let session, self.active === session else { return }
            guard finished else { Self.fail("unexpected disconnect") }
            self.active = nil
            session.close()
            self.disconnected()
        }
        session.onMessage = { [weak session] message in
            guard let session, self.active === session else { return }
            do {
                if session.channel == nil {
                    guard message.kind == (outgoing ? "pairing.answer" : "pairing.offer"),
                          !outgoing || message.sessionId == session.id, let remote = message.publicKey,
                          message.deviceId == nil, message.deviceName == nil else { Self.fail("hello") }
                    session.id = message.sessionId
                    if self.scenario == .mac07 {
                        // Test-only build 55 responder. Production has no inbound v2 path.
                        let ec = P256.KeyAgreement.PrivateKey()
                        let answer = ec.publicKey.x963Representation.base64EncodedString()
                        let material = try legacyMaterial07(privateKey: ec, remoteKey: remote, sessionID: session.id)
                        session.send(PairingMessage(kind: "pairing.answer", sessionId: session.id, publicKey: answer))
                        session.channel = PrivateChannel(sessionKey: material.key, initiator: false)
                        session.pairingKey = material.key
                        let fields = ["bridgey-auth-v2", session.id, "phone", "mac", remote, answer]
                        self.publish(Data(SHA256.hash(data: Data(fields.joined(separator: "\0").utf8))).base64EncodedString())
                        self.publish(material.code)
                        return
                    }
                    try session.acceptShare(remote)
                    // Check ordering of the signed transcript and the displayed code across implementations.
                    session.localTag = "mac"
                    session.remoteTag = "phone"
                    self.publish(Data(SHA256.hash(data: session.transcript())).base64EncodedString())
                    self.publish(session.code!)
                    return
                }
                guard message.sessionId == session.id else { Self.fail("session") }
                if message.kind == "pairing.intro" {
                    guard let invite = self.invitation,
                          let channel = session.channel,
                          message.deviceId == channel.tag(id: "phone", publicKey: "test-phone", local: false)
                    else { Self.fail("QR intro") }
                    guard session.acceptIncomingIntro(message.messageId, invitation: invite, addresses: { self.qrHosts }) else {
                        guard self.scenario == .qrRetry, !self.reconnecting, message.messageId == nil,
                              session.invitationID == nil else { Self.fail("unexpected rejection") }
                        self.active = nil
                        self.reconnecting = true
                        return
                    }
                    guard let id = session.invitationID, self.scenario != .qrRetry || self.reconnecting,
                          invite.accepts(id, on: self.qrHosts, now: self.issuedAt + 89),
                          !invite.accepts(id, on: self.qrHosts, now: self.issuedAt + 90),
                          !invite.accepts(id, on: [], now: self.issuedAt + 1) else { Self.fail("QR validity") }
                    self.invitation = nil
                    guard !LocalInvitation.allowsOffer(id, invitation: nil) else { Self.fail("QR reuse") }
                    let tag = channel.tag(id: "mac", publicKey: "test-mac", local: true)
                    session.send(PairingMessage(kind: "pairing.intro", sessionId: session.id, deviceId: tag, messageId: id))
                    return
                }
                if session.relay != nil && !session.allowsRelayMessage(message.kind) {
                    Self.fail("unapproved relay action")
                }
                if let files, message.kind.hasPrefix("files.") {
                    try files.receive(message, in: session)
                    return
                }
                if let actions, !["ping.request", "clipboard.rich", "heartbeat.ping"].contains(message.kind) {
                    try actions.receive(message, in: session)
                    return
                }
                guard let id = message.messageId, session.acceptMessageID(id) else { Self.fail("missing or duplicate ID") }
                switch message.kind {
                case "ping.request", "clipboard.rich", "files.chunk":
                    guard self.invitation == nil, let nonce = message.nonce, let ciphertext = message.ciphertext,
                          let secret = session.pairingKey else { Self.fail("missing payload") }
                    let data = try decrypt(nonce: nonce, ciphertext: ciphertext, key: secret)
                    if message.kind == "ping.request" {
                        guard try JSONDecoder().decode(PingPayload.self, from: data).version == 1
                        else { Self.fail("ping") }
                        session.send(PairingMessage(kind: "ping.ack", sessionId: session.id, messageId: id))
                    } else if message.kind == "clipboard.rich" {
                        guard let item = try JSONDecoder().decode(RichClipboardContent.self, from: data).validated(),
                              item.text == "Привет 🌉\nBridgey" else { Self.fail("clipboard") }
                        let box = try encrypt(JSONEncoder().encode(item), key: secret)
                        session.send(PairingMessage(kind: "clipboard.ack", sessionId: session.id, messageId: id))
                        session.send(PairingMessage(kind: "clipboard.rich", sessionId: session.id,
                                                    messageId: UUID().uuidString.lowercased(),
                                                    nonce: box.nonce, ciphertext: box.ciphertext))
                    } else {
                        guard message.sequence == 0, message.transferId != nil,
                              data == Data((0..<(24 * 1024)).map { UInt8(truncatingIfNeeded: $0) })
                        else { Self.fail("chunk") }
                        session.send(PairingMessage(kind: "files.chunk.ack", sessionId: session.id,
                                                    transferId: message.transferId, sequence: message.sequence))
                    }
                case "input.session.start", "input.pointer", "input.text", "input.session.stop":
                    guard self.scenario == .lanFiles, let nonce = message.nonce, let ciphertext = message.ciphertext,
                          let secret = session.pairingKey else { Self.fail("input transport") }
                    let data = try decrypt(nonce: nonce, ciphertext: ciphertext, key: secret)
                    let expected: [RemoteInputCommand] = [
                        .start(mode: .touchpad), .pointer(dx: 15, dy: -3), .text("Тест 🌉"), .stop(reason: .user)
                    ]
                    guard let input = RemoteInputMessage.parse(kind: message.kind, data: data),
                          input.sequence == nextCommand, nextCommand <= expected.count,
                          input.command == expected[nextCommand - 1],
                          nextCommand == 1 || input.inputSessionID == controlID else { Self.fail("input command") }
                    controlID = input.inputSessionID
                    nextCommand += 1
                    guard input.sequence == 1 || input.sequence == expected.count else { return }
                    let starting = input.sequence == 1
                    let reply = starting
                        ? RemoteInputReply.started(inputSessionID: input.inputSessionID, sequence: 1)
                        : RemoteInputReply.stop(inputSessionID: input.inputSessionID, sequence: 2, reason: .user)
                    let box = try encrypt(JSONSerialization.data(withJSONObject: reply), key: secret)
                    session.send(PairingMessage(kind: starting ? "input.session.started" : "input.session.stop",
                        sessionId: session.id, messageId: UUID().uuidString.lowercased(),
                        nonce: box.nonce, ciphertext: box.ciphertext))
                case "screen.viewer.pause":
                    guard self.scenario == .lanFiles, let epoch = message.sequence,
                          viewer.pause(epoch) else { Self.fail("viewer pause") }
                case "screen.viewer.resume":
                    guard self.scenario == .lanFiles, let epoch = message.sequence,
                          viewer.resume(epoch) else { Self.fail("viewer resume") }
                    session.send(PairingMessage(kind: "screen.viewer.resumed", sessionId: session.id,
                        messageId: UUID().uuidString.lowercased(), transferId: message.transferId, sequence: epoch))
                case "screen.touch.ready":
                    guard self.scenario == .lanFiles, let ticket = message.touch, UUID(uuidString: ticket) != nil,
                          let gesture = ScreenLayout.gesture(from: CGPoint(x: 200, y: 300), to: CGPoint(x: 200, y: 150),
                              in: CGRect(x: 50, y: 0, width: 300, height: 600), seconds: 0.25)
                    else { Self.fail("phone gesture") }
                    session.send(PairingMessage(kind: "screen.touch", sessionId: session.id,
                        messageId: UUID().uuidString.lowercased(), transferId: message.transferId, sequence: 1,
                        touch: ticket + "," + gesture))
                case "screen.frame":
                    if self.scenario == .lanFiles, message.sequence == 1, let bytes = message.block {
                        if let unit = try assembly.append(bytes) {
                            guard unit.width == 1600, unit.height == 900, unit.bytes.count == VideoUnit.limit else {
                                Self.fail("video framing")
                            }
                            for part in try unit.parts() {
                                session.send(PairingMessage(kind: "screen.frame", sessionId: session.id,
                                    messageId: UUID().uuidString.lowercased(), transferId: message.transferId, sequence: 1, block: part))
                            }
                        }
                        return
                    }
                    guard self.scenario == .lanFiles, message.sequence == 0,
                          let bytes = message.block, bytes.count == BlockFrame.maximum else { Self.fail("screen block") }
                    session.send(PairingMessage(kind: "screen.frame", sessionId: session.id,
                        messageId: UUID().uuidString.lowercased(), transferId: message.transferId, sequence: 0, block: bytes))
                case "heartbeat.ping":
                    if self.scenario == .lanFiles && nextCommand != 5 { Self.fail("input sequence") }
                    if let files, !files.finished { Self.fail("missing file receipt") }
                    if let actions, !actions.finished { Self.fail("missing call confirmation") }
                    finished = true
                    session.send(PairingMessage(kind: "heartbeat.pong", sessionId: session.id, messageId: id))
                default: Self.fail("unexpected frame")
                }
            } catch { Self.fail("decode") }
        }
        connection.stateUpdateHandler = { [weak session] state in
            guard let session, self.active === session else { return }
            if case .failed = state { Self.fail("connect") }
            if case .ready = state {
                if let link = session.bluetooth {
                    link.onBytes = { [weak session] data in _ = session?.consume(data) }
                    link.onFailure = { [weak session] in session?.onFailure?() }
                    link.open()
                } else {
                    session.receive()
                }
                if outgoing {
                    session.id = UUID().uuidString.lowercased()
                    do { try session.sendOffer() } catch { Self.fail("offer") }
                }
            }
        }
        connection.start(queue: .main)
    }
}
