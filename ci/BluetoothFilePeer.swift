import Foundation
import Network

// Substitute only the radio. Fragment the byte stream to exercise the
// production Bluetooth session framing, including partial lines.
final class LoopbackBluetooth: BluetoothTransport {
    let pipe: NWConnection
    var onBytes: ((Data) -> Void)?
    var onFailure: (() -> Void)?

    init(_ pipe: NWConnection) { self.pipe = pipe }

    func open() {
        pipe.receive(minimumIncompleteLength: 1, maximumLength: 509) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data { self.onBytes?(data) }
            if done || error != nil { self.onFailure?() } else { self.open() }
        }
    }

    func send(_ bytes: Data) {
        pipe.send(content: bytes, completion: .contentProcessed { error in
            if error != nil { MacInteropPeer.fail("Bluetooth write") }
        })
    }

    func close() { pipe.cancel() }
}

// Receive a generated file into an isolated folder and return the saved bytes
// with a new transfer ID. The JVM checks the digest and each byte.
final class BluetoothFilePeer {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var incoming: IncomingFileTransfer?
    private var incomingID: String?
    private var outgoing: OutgoingFileTransfer?
    private(set) var finished = false

    func receive(_ message: PairingMessage, in session: Session) throws {
        guard BluetoothListener.kinds.contains(message.kind), let key = session.pairingKey
        else { MacInteropPeer.fail("Bluetooth feature policy") }
        func payload() throws -> Data {
            guard let id = message.messageId, session.acceptMessageID(id),
                  let nonce = message.nonce, let body = message.ciphertext else { MacInteropPeer.fail("file payload") }
            return try decrypt(nonce: nonce, ciphertext: body, key: key)
        }
        func reply(_ kind: String, sequence: Int64? = nil) {
            session.send(PairingMessage(kind: kind, sessionId: session.id, transferId: incomingID, sequence: sequence))
        }
        switch message.kind {
        case "files.offer":
            let offer = try JSONDecoder().decode(FileOfferPayload.self, from: payload())
            guard incoming == nil, offer.transferId == message.transferId else { MacInteropPeer.fail("offer") }
            incomingID = offer.transferId
            incoming = try IncomingFileTransfer(offer: offer, directoryAccess: ReceiveDirectoryAccess(url: directory, scoped: false))
            reply("files.accept")
        case "files.chunk":
            guard let chunk = message.block, let incoming, let sequence = message.sequence, incomingID == message.transferId,
                  chunk.count <= (session.bluetooth != nil ? BluetoothListener.fileChunkSize : BlockFrame.maximum) else { MacInteropPeer.fail("chunk") }
            try incoming.append(chunk, sequence: sequence)
            if session.bluetooth != nil { reply("files.chunk.ack", sequence: sequence) }
        case "files.complete":
            let complete = try JSONDecoder().decode(FileCompletePayload.self, from: payload())
            guard let incoming, incomingID == complete.transferId else { MacInteropPeer.fail("complete") }
            let url = try incoming.finish(expectedHash: complete.sha256)
            reply("files.complete.ack")
            let transfer = try OutgoingFileTransfer(url: url, cancellation: FileCancellationToken())
            outgoing = transfer
            let box = try encrypt(JSONEncoder().encode(transfer.offer), key: key)
            session.send(PairingMessage(kind: "files.offer", sessionId: session.id, messageId: UUID().uuidString.lowercased(),
                                        nonce: box.nonce, ciphertext: box.ciphertext, transferId: transfer.transferID))
        case "files.accept":
            guard let outgoing, message.transferId == outgoing.transferID else { MacInteropPeer.fail("accept") }
            outgoing.send(through: session, key: key, status: { _ in }) { result in
                guard case let .success(completion) = result else { MacInteropPeer.fail("send") }
                session.send(completion)
            }
        case "files.chunk.ack":
            guard let outgoing, message.transferId == outgoing.transferID,
                  let sequence = message.sequence else { MacInteropPeer.fail("ack") }
            outgoing.acknowledge(sequence: sequence)
        case "files.complete.ack":
            guard let outgoing, message.transferId == outgoing.transferID else { MacInteropPeer.fail("receipt") }
            try FileManager.default.removeItem(at: directory)
            finished = true
        default: MacInteropPeer.fail("unexpected file frame")
        }
    }
}
