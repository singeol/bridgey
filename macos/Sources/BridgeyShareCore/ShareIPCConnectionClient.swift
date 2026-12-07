import Darwin
import Foundation

public enum ShareClientError: Error, Equatable, Sendable {
    case unreachable
    case authNotReady
    case hostUnverifiable
    case authenticationFailed
    case readFailed
    case cancelled
    case failed
}

public final class ShareUploadCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var activeFD: Int32 = -1

    public init() {}

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    public func attach(fd: Int32) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !cancelled else { return false }
        activeFD = fd
        return true
    }

    public func detach(fd: Int32) {
        lock.lock()
        defer { lock.unlock() }
        if activeFD == fd {
            activeFD = -1
        }
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        let fd = activeFD
        lock.unlock()
        if fd >= 0 {
            _ = Darwin.shutdown(fd, SHUT_RDWR)
        }
    }
}

public protocol ShareUploadByteReader {
    func read(upToCount count: Int) throws -> Data?
    func close()
}

public final class FileHandleUploadByteReader: ShareUploadByteReader {
    private let handle: FileHandle
    private let scopedURL: URL?
    private var closed = false

    public init(url: URL) throws {
        let accessed = url.startAccessingSecurityScopedResource()
        do {
            self.handle = try FileHandle(forReadingFrom: url)
            self.scopedURL = accessed ? url : nil
        } catch {
            if accessed { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    deinit {
        close()
    }

    public func read(upToCount count: Int) throws -> Data? {
        try handle.read(upToCount: count)
    }

    public func close() {
        guard !closed else { return }
        closed = true
        try? handle.close()
        scopedURL?.stopAccessingSecurityScopedResource()
    }
}

public struct ShareUploadItem {
    public let payload: ShareItemPayload
    public let openReader: () throws -> ShareUploadByteReader

    public init(payload: ShareItemPayload, openReader: @escaping () throws -> ShareUploadByteReader) {
        self.payload = payload
        self.openReader = openReader
    }

    public init(payload: ShareItemPayload, fileURL: URL?) {
        self.payload = payload
        self.openReader = {
            guard let fileURL else { throw POSIXError(.ENOENT) }
            return try FileHandleUploadByteReader(url: fileURL)
        }
    }
}

private enum SocketReadResult {
    case frame(ShareIPCFrame)
    case eof
    case invalidFrame
    case cancelled
}

private final class LoopbackSocket {
    private let descriptor: Int32
    private let cancellation: ShareUploadCancellation?

    enum ConnectOutcome {
        case connected(LoopbackSocket)
        case unreachable
        case cancelled
    }

    private init(descriptor: Int32, cancellation: ShareUploadCancellation?) {
        self.descriptor = descriptor
        self.cancellation = cancellation
    }

    static func connect(
        port: UInt16,
        timeoutSeconds: Int,
        cancellation: ShareUploadCancellation?
    ) -> ConnectOutcome {
        if cancellation?.isCancelled == true { return .cancelled }
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return .unreachable }
        if let cancellation, !cancellation.attach(fd: fd) {
            Darwin.close(fd)
            return .cancelled
        }

        var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)
        let ok = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard ok == 0 else {
            cancellation?.detach(fd: fd)
            Darwin.close(fd)
            return cancellation?.isCancelled == true ? .cancelled : .unreachable
        }
        if cancellation?.isCancelled == true {
            cancellation?.detach(fd: fd)
            Darwin.close(fd)
            return .cancelled
        }
        return .connected(LoopbackSocket(descriptor: fd, cancellation: cancellation))
    }

    deinit {
        cancellation?.detach(fd: descriptor)
        Darwin.close(descriptor)
    }

    func send(_ frame: ShareIPCFrame) -> Bool {
        if cancellation?.isCancelled == true { return false }
        let data = frame.encode()
        var offset = 0
        return data.withUnsafeBytes { raw in
            while offset < data.count {
                if cancellation?.isCancelled == true { return false }
                let written = Darwin.send(descriptor, raw.baseAddress!.advanced(by: offset), data.count - offset, 0)
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }

    func readFrame(_ buffer: inout ShareIPCFrameBuffer) -> SocketReadResult {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            if cancellation?.isCancelled == true { return .cancelled }
            do {
                if let frame = try buffer.nextFrame() { return .frame(frame) }
            } catch {
                return .invalidFrame
            }
            let count = Darwin.recv(descriptor, &chunk, chunk.count, 0)
            if count <= 0 {
                return cancellation?.isCancelled == true ? .cancelled : .eof
            }
            buffer.append(Data(chunk[0..<count]))
        }
    }
}

public enum ShareIPCConnectionClient {
    public static func fetchStatusBlocking(
        port: UInt16 = ShareIPC.port,
        session: ShareAuthSession,
        timeoutSeconds: Int = 5,
        cancellation: ShareUploadCancellation? = nil
    ) -> Result<ShareStatusResponse, ShareClientError> {
        let socket: LoopbackSocket
        switch LoopbackSocket.connect(port: port, timeoutSeconds: timeoutSeconds, cancellation: cancellation) {
        case let .connected(connected): socket = connected
        case .unreachable: return .failure(.unreachable)
        case .cancelled: return .failure(.cancelled)
        }

        var buffer = ShareIPCFrameBuffer()
        if case let .failure(error) = performMutualAuth(socket: socket, buffer: &buffer, session: session, cancellation: cancellation) {
            return .failure(error)
        }

        guard socket.send(ShareIPCFrame(kind: .statusRequest)) else {
            return .failure(cancellation?.isCancelled == true ? .cancelled : .failed)
        }
        switch socket.readFrame(&buffer) {
        case let .frame(frame) where frame.kind == .statusResponse:
            guard let status = try? JSONDecoder().decode(ShareStatusResponse.self, from: frame.payload) else {
                return .failure(.failed)
            }
            return .success(status)
        case .cancelled:
            return .failure(.cancelled)
        case .frame, .eof, .invalidFrame:
            return .failure(.failed)
        }
    }

    public static func submitBlocking(
        port: UInt16 = ShareIPC.port,
        session: ShareAuthSession,
        items: [ShareUploadItem],
        targetDeviceID: String?,
        timeoutSeconds: Int = 60,
        cancellation: ShareUploadCancellation? = nil,
        progress: @Sendable (Double) -> Void
    ) -> Result<ShareSubmitResponse, ShareClientError> {
        let socket: LoopbackSocket
        switch LoopbackSocket.connect(port: port, timeoutSeconds: timeoutSeconds, cancellation: cancellation) {
        case let .connected(connected): socket = connected
        case .unreachable: return .failure(.unreachable)
        case .cancelled: return .failure(.cancelled)
        }

        var buffer = ShareIPCFrameBuffer()
        if case let .failure(error) = performMutualAuth(socket: socket, buffer: &buffer, session: session, cancellation: cancellation) {
            return .failure(error)
        }

        guard let request = try? JSONEncoder().encode(ShareSubmitRequest(targetDeviceID: targetDeviceID, items: items.map(\.payload))),
              socket.send(ShareIPCFrame(kind: .shareRequest, payload: request)) else {
            return .failure(cancellation?.isCancelled == true ? .cancelled : .failed)
        }

        let response: ShareSubmitResponse
        switch socket.readFrame(&buffer) {
        case let .frame(frame) where frame.kind == .shareResponse:
            guard let decoded = try? JSONDecoder().decode(ShareSubmitResponse.self, from: frame.payload) else {
                return .failure(.failed)
            }
            response = decoded
        case .cancelled:
            return .failure(.cancelled)
        case .frame, .eof, .invalidFrame:
            return .failure(.failed)
        }

        guard response.status == .needUpload, let indices = response.uploadIndices, let token = response.uploadToken else {
            return .success(response)
        }

        var totalBytes: Int64 = 0
        for index in indices {
            guard items.indices.contains(index),
                  let expectedSize = items[index].payload.size,
                  expectedSize >= 0 else {
                return .failure(.readFailed)
            }
            totalBytes += expectedSize
        }
        let total = max(Int64(1), totalBytes)
        var sent: Int64 = 0

        for index in indices {
            if cancellation?.isCancelled == true { return .failure(.cancelled) }
            guard let expectedSize = items[index].payload.size, expectedSize >= 0 else {
                return .failure(.readFailed)
            }
            let reader: ShareUploadByteReader
            do {
                reader = try items[index].openReader()
            } catch {
                return .failure(.readFailed)
            }
            defer { reader.close() }

            var fileBytesSent: Int64 = 0
            while true {
                if cancellation?.isCancelled == true { return .failure(.cancelled) }
                let chunk: Data?
                do {
                    chunk = try reader.read(upToCount: ShareIPC.maxDataChunkBytes)
                } catch {
                    return .failure(.readFailed)
                }
                guard let chunk, !chunk.isEmpty else { break }
                if cancellation?.isCancelled == true { return .failure(.cancelled) }

                let chunkBytes = Int64(chunk.count)
                guard fileBytesSent + chunkBytes <= expectedSize else {
                    return .failure(.readFailed)
                }
                let payload = encodeUploadChunk(itemIndex: UInt32(index), data: chunk)
                guard socket.send(ShareIPCFrame(kind: .uploadChunk, payload: payload)) else {
                    return .failure(cancellation?.isCancelled == true ? .cancelled : .failed)
                }
                fileBytesSent += chunkBytes
                sent += chunkBytes
                progress(min(1, Double(sent) / Double(total)))
            }

            if cancellation?.isCancelled == true { return .failure(.cancelled) }
            guard fileBytesSent == expectedSize else {
                return .failure(.readFailed)
            }
        }

        if cancellation?.isCancelled == true { return .failure(.cancelled) }
        guard let finish = try? JSONEncoder().encode(ShareUploadFinishRequest(uploadToken: token)),
              socket.send(ShareIPCFrame(kind: .uploadFinish, payload: finish)) else {
            return .failure(cancellation?.isCancelled == true ? .cancelled : .failed)
        }
        switch socket.readFrame(&buffer) {
        case let .frame(finalFrame) where finalFrame.kind == .shareResponse:
            guard let result = try? JSONDecoder().decode(ShareSubmitResponse.self, from: finalFrame.payload) else {
                return .failure(.failed)
            }
            return .success(result)
        case .cancelled:
            return .failure(.cancelled)
        case .frame, .eof, .invalidFrame:
            return .failure(.failed)
        }
    }

    private static func performMutualAuth(
        socket: LoopbackSocket,
        buffer: inout ShareIPCFrameBuffer,
        session: ShareAuthSession,
        cancellation: ShareUploadCancellation?
    ) -> Result<Void, ShareClientError> {
        if cancellation?.isCancelled == true { return .failure(.cancelled) }
        guard let clientNonce = ShareAuthCrypto.randomNonce(),
              let helloPayload = try? JSONEncoder().encode(ShareAuthHello(
                  sessionID: session.id,
                  clientNonce: ShareBase64URL.encode(clientNonce)
              )),
              socket.send(ShareIPCFrame(kind: .authHello, payload: helloPayload)) else {
            return .failure(cancellation?.isCancelled == true ? .cancelled : .failed)
        }

        let challengeFrame: ShareIPCFrame
        switch socket.readFrame(&buffer) {
        case let .frame(frame):
            challengeFrame = frame
        case .eof:
            return .failure(.authNotReady)
        case .cancelled:
            return .failure(.cancelled)
        case .invalidFrame:
            return .failure(.authenticationFailed)
        }

        guard challengeFrame.kind == .authChallenge,
              let challenge = try? JSONDecoder().decode(ShareAuthChallenge.self, from: challengeFrame.payload),
              let serverNonce = ShareBase64URL.decode(challenge.serverNonce),
              serverNonce.count == ShareAuthCrypto.nonceByteCount,
              let hostProof = ShareBase64URL.decode(challenge.hostProof),
              ShareAuthCrypto.verifyHostProof(
                  hostProof,
                  secret: session.secret,
                  sessionID: session.id,
                  clientNonce: clientNonce,
                  serverNonce: serverNonce
              ) else {
            return .failure(.authenticationFailed)
        }

        let clientProof = ShareAuthCrypto.clientProof(
            secret: session.secret,
            sessionID: session.id,
            clientNonce: clientNonce,
            serverNonce: serverNonce
        )
        guard let confirmPayload = try? JSONEncoder().encode(ShareAuthConfirm(
            clientProof: ShareBase64URL.encode(clientProof)
        )),
              socket.send(ShareIPCFrame(kind: .authConfirm, payload: confirmPayload)) else {
            return .failure(cancellation?.isCancelled == true ? .cancelled : .failed)
        }
        return .success(())
    }
}
