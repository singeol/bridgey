import Foundation

// Inside PrivateChannel only. Byte 1, compact JSON header, LF and raw bytes.
enum BlockFrame {
    static let capability = "binary_chunks_v1"
    static let maximum = 60 * 1024

    private static func validate(_ m: PairingMessage, _ size: Int) throws {
        guard m.kind == "files.chunk" || m.kind == "screen.frame", (1...maximum).contains(size),
              m.messageId != nil, m.transferId != nil, (m.sequence ?? -1) >= 0,
              m.nonce == nil, m.ciphertext == nil else { throw PairingError.invalidMessage }
    }

    static func encode(_ message: PairingMessage) throws -> Data {
        guard let block = message.block else { throw PairingError.invalidMessage }
        try validate(message, block.count)
        var meta = message
        meta.block = nil
        let header = try JSONEncoder().encode(meta)
        guard header.count <= 512 else { throw PairingError.invalidMessage }
        var result = Data([1])
        result.append(header)
        result.append(10)
        result.append(block)
        return result
    }

    static func decode(_ frame: Data) throws -> PairingMessage {
        guard frame.first == 1 else { return try decodeProtocolMessage(frame) }
        guard let split = frame.prefix(514).firstIndex(of: 10), split > frame.startIndex + 1 else {
            throw PairingError.invalidMessage
        }
        var message = try decodeProtocolMessage(Data(frame[(frame.startIndex + 1)..<split]))
        let block = frame[(split + 1)...]
        try validate(message, block.count)
        message.block = Data(block)
        return message
    }
}
