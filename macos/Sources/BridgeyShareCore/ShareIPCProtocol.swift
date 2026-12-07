import Foundation

public enum ShareIPC {
    public static let port: UInt16 = 42_459
    public static let magic: [UInt8] = [0x42, 0x52, 0x53, 0x48] // "BRSH"
    public static let version: UInt8 = 1
    public static let headerBytes = 10
    public static let maxControlFrameBytes = 64 * 1024
    public static let maxDataChunkBytes = 64 * 1024
    public static let maxItemsPerShare = 100
    public static let maxStreamedFileBytes: Int64 = 512 * 1024 * 1024
    public static let maxClipboardTextBytes = 32 * 1024
    public static let maxLargeTextFileBytes = 1024 * 1024
}

public enum ShareIPCFrameKind: UInt8, Sendable, Equatable {
    case statusRequest = 1
    case statusResponse = 2
    case shareRequest = 3
    case shareResponse = 4
    case uploadChunk = 5
    case uploadFinish = 6
    case authHello = 7
    case authChallenge = 8
    case authConfirm = 9

    var maxPayloadBytes: Int {
        switch self {
        case .uploadChunk:
            return 4 + ShareIPC.maxDataChunkBytes
        case .statusRequest, .statusResponse, .shareRequest, .shareResponse, .uploadFinish,
             .authHello, .authChallenge, .authConfirm:
            return ShareIPC.maxControlFrameBytes
        }
    }
}

public struct ShareAuthHello: Codable, Equatable, Sendable {
    public let sessionID: String
    public let clientNonce: String

    public init(sessionID: String, clientNonce: String) {
        self.sessionID = sessionID
        self.clientNonce = clientNonce
    }
}

public struct ShareAuthChallenge: Codable, Equatable, Sendable {
    public let serverNonce: String
    public let hostProof: String

    public init(serverNonce: String, hostProof: String) {
        self.serverNonce = serverNonce
        self.hostProof = hostProof
    }
}

public struct ShareAuthConfirm: Codable, Equatable, Sendable {
    public let clientProof: String

    public init(clientProof: String) {
        self.clientProof = clientProof
    }
}

public enum ShareIPCFrameError: Error, Equatable, Sendable {
    case invalidMagic
    case unsupportedVersion
    case unknownKind
    case frameTooLarge
}

public struct ShareIPCFrame: Equatable, Sendable {
    public let kind: ShareIPCFrameKind
    public let payload: Data

    public init(kind: ShareIPCFrameKind, payload: Data = Data()) {
        self.kind = kind
        self.payload = payload
    }

    public func encode() -> Data {
        var data = Data(capacity: ShareIPC.headerBytes + payload.count)
        data.append(contentsOf: ShareIPC.magic)
        data.append(ShareIPC.version)
        data.append(kind.rawValue)
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
        data.append(payload)
        return data
    }
}

public struct ShareIPCFrameBuffer: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ data: Data) {
        buffer.append(data)
    }

    public mutating func nextFrame() throws -> ShareIPCFrame? {
        let prefixCount = min(buffer.count, ShareIPC.magic.count)
        if prefixCount > 0, !buffer.prefix(prefixCount).elementsEqual(ShareIPC.magic.prefix(prefixCount)) {
            buffer.removeAll()
            throw ShareIPCFrameError.invalidMagic
        }
        guard buffer.count >= ShareIPC.headerBytes else { return nil }

        let start = buffer.startIndex
        let version = buffer[start + 4]
        guard version == ShareIPC.version else {
            buffer.removeAll()
            throw ShareIPCFrameError.unsupportedVersion
        }

        guard let kind = ShareIPCFrameKind(rawValue: buffer[start + 5]) else {
            buffer.removeAll()
            throw ShareIPCFrameError.unknownKind
        }

        let length = (Int(buffer[start + 6]) << 24)
            | (Int(buffer[start + 7]) << 16)
            | (Int(buffer[start + 8]) << 8)
            | Int(buffer[start + 9])

        guard length <= kind.maxPayloadBytes else {
            buffer.removeAll()
            throw ShareIPCFrameError.frameTooLarge
        }

        let totalBytes = ShareIPC.headerBytes + length
        guard buffer.count >= totalBytes else { return nil }

        let payloadStart = buffer.index(start, offsetBy: ShareIPC.headerBytes)
        let payloadEnd = buffer.index(start, offsetBy: totalBytes)
        let payload = Data(buffer[payloadStart..<payloadEnd])
        buffer.removeFirst(totalBytes)
        return ShareIPCFrame(kind: kind, payload: payload)
    }
}

public func encodeUploadChunk(itemIndex: UInt32, data: Data) -> Data {
    var payload = Data(capacity: 4 + data.count)
    var index = itemIndex.bigEndian
    withUnsafeBytes(of: &index) { payload.append(contentsOf: $0) }
    payload.append(data)
    return payload
}

public func decodeUploadChunk(_ payload: Data) -> (itemIndex: Int, data: Data)? {
    guard payload.count >= 4 else { return nil }
    let start = payload.startIndex
    let rawIndex = (UInt32(payload[start]) << 24)
        | (UInt32(payload[start + 1]) << 16)
        | (UInt32(payload[start + 2]) << 8)
        | UInt32(payload[start + 3])
    guard let itemIndex = Int(exactly: rawIndex) else { return nil }
    let dataStart = payload.index(start, offsetBy: 4)
    return (itemIndex, Data(payload[dataStart...]))
}

public struct ShareDeviceSnapshot: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let connected: Bool
    public let selected: Bool
    public let filesAvailable: Bool
    public let foldersAvailable: Bool
    public let linksAvailable: Bool
    public let clipboardAvailable: Bool

    public init(
        id: String,
        name: String,
        connected: Bool,
        selected: Bool,
        filesAvailable: Bool,
        foldersAvailable: Bool,
        linksAvailable: Bool,
        clipboardAvailable: Bool
    ) {
        self.id = id
        self.name = name
        self.connected = connected
        self.selected = selected
        self.filesAvailable = filesAvailable
        self.foldersAvailable = foldersAvailable
        self.linksAvailable = linksAvailable
        self.clipboardAvailable = clipboardAvailable
    }
}

public struct ShareStatusResponse: Codable, Equatable, Sendable {
    public let devices: [ShareDeviceSnapshot]
    public let selectedDeviceID: String?

    public init(devices: [ShareDeviceSnapshot], selectedDeviceID: String?) {
        self.devices = devices
        self.selectedDeviceID = selectedDeviceID
    }
}

/// Only streamed file payloads, validated web URLs, and text can cross the IPC boundary.
/// The non-sandboxed host never accepts or opens raw filesystem paths from IPC.
public enum ShareItemKind: String, Codable, Equatable, Sendable {
    case streamedFile
    case webURL
    case text
}

public struct ShareItemPayload: Codable, Equatable, Sendable {
    public let kind: ShareItemKind
    public let displayName: String?
    public let mimeType: String?
    public let size: Int64?
    public let url: String?
    public let text: String?

    public init(
        kind: ShareItemKind,
        displayName: String? = nil,
        mimeType: String? = nil,
        size: Int64? = nil,
        url: String? = nil,
        text: String? = nil
    ) {
        self.kind = kind
        self.displayName = displayName
        self.mimeType = mimeType
        self.size = size
        self.url = url
        self.text = text
    }
}

public struct ShareSubmitRequest: Codable, Equatable, Sendable {
    public let targetDeviceID: String?
    public let items: [ShareItemPayload]

    public init(targetDeviceID: String?, items: [ShareItemPayload]) {
        self.targetDeviceID = targetDeviceID
        self.items = items
    }
}

public enum ShareSubmitStatus: String, Codable, Equatable, Sendable {
    case accepted
    case queuedWaitingForConnection
    case needUpload
    case rejected
}

public struct ShareSubmitResponse: Codable, Equatable, Sendable {
    public let status: ShareSubmitStatus
    public let message: String
    public let uploadIndices: [Int]?
    public let uploadToken: String?

    public init(
        status: ShareSubmitStatus,
        message: String,
        uploadIndices: [Int]? = nil,
        uploadToken: String? = nil
    ) {
        self.status = status
        self.message = message
        self.uploadIndices = uploadIndices
        self.uploadToken = uploadToken
    }
}

public struct ShareUploadFinishRequest: Codable, Equatable, Sendable {
    public let uploadToken: String

    public init(uploadToken: String) {
        self.uploadToken = uploadToken
    }
}

public enum SharePathClassifier {
    public static func sanitizeFileName(_ name: String) -> String {
        let lastComponent = name.replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/", omittingEmptySubsequences: true)
            .last
            .map(String.init) ?? ""
        let filteredScalars = lastComponent.unicodeScalars.filter { scalar in
            scalar != "/" && scalar != ":" && scalar.value >= 0x20 && scalar.value != 0x7f
        }
        var cleaned = String(String.UnicodeScalarView(filteredScalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned != ".", cleaned != ".." else {
            return "SharedFile"
        }
        return truncateUTF8(cleaned, maxBytes: 200)
    }

    private static func truncateUTF8(_ value: String, maxBytes: Int) -> String {
        guard value.utf8.count > maxBytes else { return value }
        if let dotIndex = value.lastIndex(of: "."), dotIndex > value.startIndex {
            let ext = String(value[dotIndex...])
            let extBytes = ext.utf8.count
            if extBytes <= 32, maxBytes > extBytes {
                let stemBudget = maxBytes - extBytes
                let stem = prefixUTF8(String(value[..<dotIndex]), maxBytes: stemBudget)
                if !stem.isEmpty {
                    return stem + ext
                }
            }
        }
        let truncated = prefixUTF8(value, maxBytes: maxBytes)
        return truncated.isEmpty ? "SharedFile" : truncated
    }

    private static func prefixUTF8(_ value: String, maxBytes: Int) -> String {
        var result = ""
        var bytes = 0
        for character in value {
            let charBytes = String(character).utf8.count
            if bytes + charBytes > maxBytes { break }
            result.append(character)
            bytes += charBytes
        }
        return result
    }

    public static func validatedWebURL(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty,
              text.utf8.count <= 4096,
              !text.unicodeScalars.contains(where: {
                  CharacterSet.whitespacesAndNewlines.contains($0) || $0.value < 32 || $0 == "\\"
              }),
              let parts = URLComponents(string: text),
              let scheme = parts.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil,
              parts.port == nil || (1...65535).contains(parts.port!) else {
            return nil
        }
        return text
    }
}
