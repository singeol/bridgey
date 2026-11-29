import AppKit
import BridgeyShareCore
import Darwin
import Foundation

enum ShareClientError: Error {
    case unreachable
    case failed
}

/// A blocking loopback socket. All calls run off the main thread.
private final class LoopbackSocket {
    private let descriptor: Int32

    init?(timeoutSeconds: Int) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = ShareIPC.port.bigEndian
        address.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            close(fd)
            return nil
        }
        descriptor = fd
    }

    deinit { close(descriptor) }

    func send(_ frame: ShareIPCFrame) -> Bool {
        let data = frame.encode()
        var offset = 0
        return data.withUnsafeBytes { raw in
            while offset < data.count {
                let written = Darwin.send(descriptor, raw.baseAddress!.advanced(by: offset), data.count - offset, 0)
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }

    func readFrame(_ buffer: inout ShareIPCFrameBuffer) -> ShareIPCFrame? {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            do {
                if let frame = try buffer.nextFrame() { return frame }
            } catch {
                return nil
            }
            let count = recv(descriptor, &chunk, chunk.count, 0)
            if count <= 0 { return nil }
            buffer.append(Data(chunk[0..<count]))
        }
    }
}

enum ShareIPCClient {
    static func fetchStatus(autoLaunch: Bool) async -> Result<ShareStatusResponse, ShareClientError> {
        var result = await Task.detached { statusBlocking() }.value
        guard autoLaunch, case .failure(.unreachable) = result else { return result }
        wakeBridgey(activate: false)
        for _ in 0..<17 {
            try? await Task.sleep(nanoseconds: 300_000_000)
            result = await Task.detached { statusBlocking() }.value
            if case .failure(.unreachable) = result { continue }
            break
        }
        return result
    }

    static func submit(
        items: [ExtractedShareItem],
        targetDeviceID: String?,
        progress: @escaping @Sendable (Double) -> Void
    ) async -> Result<ShareSubmitResponse, ShareClientError> {
        await Task.detached { submitBlocking(items, targetDeviceID, progress) }.value
    }

    static func wakeBridgey(activate: Bool) {
        guard let url = URL(string: "bridgey://wake") else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = activate
        NSWorkspace.shared.open(url, configuration: configuration) { _, _ in }
    }

    private static func statusBlocking() -> Result<ShareStatusResponse, ShareClientError> {
        guard let socket = LoopbackSocket(timeoutSeconds: 5) else { return .failure(.unreachable) }
        var buffer = ShareIPCFrameBuffer()
        guard socket.send(ShareIPCFrame(kind: .statusRequest)),
              let frame = socket.readFrame(&buffer), frame.kind == .statusResponse,
              let status = try? JSONDecoder().decode(ShareStatusResponse.self, from: frame.payload) else {
            return .failure(.failed)
        }
        return .success(status)
    }

    private static func submitBlocking(
        _ items: [ExtractedShareItem],
        _ target: String?,
        _ progress: @Sendable (Double) -> Void
    ) -> Result<ShareSubmitResponse, ShareClientError> {
        guard let socket = LoopbackSocket(timeoutSeconds: 60) else { return .failure(.unreachable) }
        var buffer = ShareIPCFrameBuffer()
        guard let request = try? JSONEncoder().encode(ShareSubmitRequest(targetDeviceID: target, items: items.map(\.payload))),
              socket.send(ShareIPCFrame(kind: .shareRequest, payload: request)),
              let frame = socket.readFrame(&buffer), frame.kind == .shareResponse,
              let response = try? JSONDecoder().decode(ShareSubmitResponse.self, from: frame.payload) else {
            return .failure(.failed)
        }
        guard response.status == .needUpload, let indices = response.uploadIndices, let token = response.uploadToken else {
            return .success(response)
        }
        let total = max(1, indices.reduce(Int64(0)) { $0 + (items.indices.contains($1) ? (items[$1].payload.size ?? 0) : 0) })
        var sent: Int64 = 0
        for index in indices {
            guard items.indices.contains(index), let url = items[index].localFileURL,
                  let handle = try? FileHandle(forReadingFrom: url) else { return .failure(.failed) }
            defer { try? handle.close() }
            while let chunk = try? handle.read(upToCount: ShareIPC.maxDataChunkBytes), !chunk.isEmpty {
                let payload = encodeUploadChunk(itemIndex: UInt32(index), data: chunk)
                guard socket.send(ShareIPCFrame(kind: .uploadChunk, payload: payload)) else { return .failure(.failed) }
                sent += Int64(chunk.count)
                progress(min(1, Double(sent) / Double(total)))
            }
        }
        guard let finish = try? JSONEncoder().encode(ShareUploadFinishRequest(uploadToken: token)),
              socket.send(ShareIPCFrame(kind: .uploadFinish, payload: finish)),
              let final = socket.readFrame(&buffer), final.kind == .shareResponse,
              let result = try? JSONDecoder().decode(ShareSubmitResponse.self, from: final.payload) else {
            return .failure(.failed)
        }
        return .success(result)
    }
}
