import BridgeyShareCore
import Foundation
import Network

struct ResolvedShareRequest {
    let targetDeviceID: String?
    let fileURLs: [URL]
    let tempFileURLs: Set<URL>
    let webURLs: [String]
    let texts: [String]

    func cleanupTempFiles() { cleanupShareTempFiles(tempFileURLs) }
}

let shareIncomingStagingRoot = FileManager.default.temporaryDirectory
    .appendingPathComponent("bridgey-share-incoming", isDirectory: true)

func cleanupShareTempFiles(_ urls: Set<URL>) {
    guard !urls.isEmpty else { return }
    let root = shareIncomingStagingRoot.standardizedFileURL.path
    let fileManager = FileManager.default
    var dirs: Set<URL> = []
    for url in urls {
        try? fileManager.removeItem(at: url)
        let parent = url.deletingLastPathComponent().standardizedFileURL
        if parent.deletingLastPathComponent().standardizedFileURL.path == root { dirs.insert(parent) }
    }
    for dir in dirs {
        if let contents = try? fileManager.contentsOfDirectory(atPath: dir.path), contents.isEmpty {
            try? fileManager.removeItem(at: dir)
        }
    }
}

@MainActor
final class ShareIPCServer {
    private static let maxConnections = 4
    private static let idleTimeoutSeconds: TimeInterval = 30
    private static let staleTTL: TimeInterval = 24 * 60 * 60

    private let port: UInt16
    private let peerVerifier: SharePeerVerifying
    private let authStore = ShareAuthStore()
    private let statusProvider: () -> ShareStatusResponse
    private let shareHandler: (ResolvedShareRequest) -> ShareSubmitResponse
    private var listener: NWListener?
    private var sessions: [ObjectIdentifier: ShareClientSession] = [:]

    var listeningPort: UInt16? { listener?.port?.rawValue }

    init(
        port: UInt16 = ShareIPC.port,
        peerVerifier: SharePeerVerifying = LiveSharePeerVerifier(),
        statusProvider: @escaping () -> ShareStatusResponse,
        shareHandler: @escaping (ResolvedShareRequest) -> ShareSubmitResponse
    ) {
        self.port = port
        self.peerVerifier = peerVerifier
        self.statusProvider = statusProvider
        self.shareHandler = shareHandler
    }

    func start(onReady: (@MainActor (UInt16?) -> Void)? = nil) {
        guard listener == nil else {
            onReady?(listeningPort)
            return
        }
        pruneStaleStaging()
        do {
            let endpointPort: NWEndpoint.Port
            if port == 0 {
                endpointPort = .any
            } else if let explicit = NWEndpoint.Port(rawValue: port) {
                endpointPort = explicit
            } else {
                onReady?(nil)
                return
            }
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: endpointPort)
            let listener = try NWListener(using: parameters)
            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in self?.accept(connection) }
            }
            var readyNotified = false
            listener.stateUpdateHandler = { [weak listener] state in
                Task { @MainActor in
                    switch state {
                    case .ready:
                        if !readyNotified {
                            readyNotified = true
                            onReady?(listener?.port?.rawValue)
                        }
                    case let .failed(error):
                        NSLog("SHARE_IPC listener failed error=%@", String(describing: error))
                        if !readyNotified {
                            readyNotified = true
                            onReady?(nil)
                        }
                    default:
                        break
                    }
                }
            }
            listener.start(queue: .main)
            self.listener = listener
        } catch {
            NSLog("SHARE_IPC could not start listener error=%@", String(describing: error))
            onReady?(nil)
        }
    }

    func registerAuthSession(_ session: ShareAuthSession) {
        authStore.register(session)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        let activeSessions = Array(sessions.values)
        sessions.removeAll()
        activeSessions.forEach { $0.close() }
    }

    private func accept(_ connection: NWConnection) {
        let localPort = listeningPort ?? port
        guard localPort > 0, peerVerifier.isAuthorized(endpoint: connection.endpoint, localPort: localPort) else {
            NSLog("SHARE_IPC rejected unauthorized peer")
            connection.cancel()
            return
        }
        guard sessions.count < Self.maxConnections else {
            connection.cancel()
            return
        }
        let session = ShareClientSession(
            connection: connection,
            idleTimeout: Self.idleTimeoutSeconds,
            authStore: authStore,
            statusProvider: statusProvider,
            shareHandler: shareHandler
        )
        let key = ObjectIdentifier(session)
        sessions[key] = session
        session.onClose = { [weak self] in self?.sessions.removeValue(forKey: key) }
        session.start()
    }

    private func pruneStaleStaging() {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: shareIncomingStagingRoot,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) else { return }
        let cutoff = Date().addingTimeInterval(-Self.staleTTL)
        for entry in entries {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < cutoff { try? fileManager.removeItem(at: entry) }
        }
    }
}

private final class UploadTarget {
    let url: URL
    let handle: FileHandle
    let expectedSize: Int64
    var bytesWritten: Int64 = 0
    init(url: URL, handle: FileHandle, expectedSize: Int64) {
        self.url = url
        self.handle = handle
        self.expectedSize = expectedSize
    }
}

private final class PendingUpload {
    let token: String
    let targetDeviceID: String?
    let stagingDir: URL
    let targets: [Int: UploadTarget]
    let webURLs: [String]
    let texts: [String]
    var totalBytes: Int64 = 0

    init(token: String, targetDeviceID: String?, stagingDir: URL,
         targets: [Int: UploadTarget], webURLs: [String], texts: [String]) {
        self.token = token
        self.targetDeviceID = targetDeviceID
        self.stagingDir = stagingDir
        self.targets = targets
        self.webURLs = webURLs
        self.texts = texts
    }
}

private enum ShareSessionError: Error {
    case invalid(String)
    case unexpected
}

@MainActor
private final class ShareClientSession {
    private enum AuthState {
        case awaitingHello
        case awaitingConfirm(expectedClientProof: Data)
        case authenticated
    }

    private let connection: NWConnection
    private let idleTimeout: TimeInterval
    private let authStore: ShareAuthStore
    private let statusProvider: () -> ShareStatusResponse
    private let shareHandler: (ResolvedShareRequest) -> ShareSubmitResponse
    private var authState: AuthState = .awaitingHello
    private var frames = ShareIPCFrameBuffer()
    private var idleTimer: DispatchWorkItem?
    private var pending: PendingUpload?
    private var closed = false
    var onClose: (() -> Void)?

    init(
        connection: NWConnection,
        idleTimeout: TimeInterval,
        authStore: ShareAuthStore,
        statusProvider: @escaping () -> ShareStatusResponse,
        shareHandler: @escaping (ResolvedShareRequest) -> ShareSubmitResponse
    ) {
        self.connection = connection
        self.idleTimeout = idleTimeout
        self.authStore = authStore
        self.statusProvider = statusProvider
        self.shareHandler = shareHandler
    }

    func start() {
        resetIdleTimer()
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, !self.closed else { return }
                switch state {
                case .ready: self.receiveLoop()
                case .failed, .cancelled: self.close()
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    func close() {
        guard !closed else { return }
        closed = true
        idleTimer?.cancel()
        idleTimer = nil
        discardPendingUpload()
        connection.cancel()
        let callback = onClose
        onClose = nil
        callback?()
    }

    private func discardPendingUpload() {
        guard let upload = pending else { return }
        pending = nil
        upload.targets.values.forEach { try? $0.handle.close() }
        try? FileManager.default.removeItem(at: upload.stagingDir)
    }

    private func resetIdleTimer() {
        idleTimer?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.close() }
        idleTimer = work
        DispatchQueue.main.asyncAfter(deadline: .now() + idleTimeout, execute: work)
    }

    private func receiveLoop() {
        guard !closed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 128 * 1024) { [weak self] data, _, complete, error in
            Task { @MainActor [weak self] in
                self?.handle(data: data, complete: complete, error: error)
            }
        }
    }

    private func handle(data: Data?, complete: Bool, error: NWError?) {
        guard !closed else { return }
        if let data, !data.isEmpty {
            resetIdleTimer()
            frames.append(data)
            do {
                while let frame = try frames.nextFrame() {
                    try process(frame)
                    if closed { return }
                }
            } catch let ShareSessionError.invalid(message) {
                rejectAndClose(message)
                return
            } catch {
                close()
                return
            }
        }
        if error != nil || complete { close() } else { receiveLoop() }
    }

    private func process(_ frame: ShareIPCFrame) throws {
        switch frame.kind {
        case .authHello:
            guard case .awaitingHello = authState else { throw ShareSessionError.unexpected }
            let hello = try JSONDecoder().decode(ShareAuthHello.self, from: frame.payload)
            guard let step = authStore.beginHandshake(hello: hello) else {
                NSLog("SHARE_IPC rejected unknown or replayed auth session")
                throw ShareSessionError.unexpected
            }
            authState = .awaitingConfirm(expectedClientProof: step.expectedClientProof)
            send(.authChallenge, try JSONEncoder().encode(step.challenge))
        case .authConfirm:
            guard case let .awaitingConfirm(expectedClientProof) = authState else {
                throw ShareSessionError.unexpected
            }
            let confirm = try JSONDecoder().decode(ShareAuthConfirm.self, from: frame.payload)
            guard authStore.verifyConfirm(confirm, expectedClientProof: expectedClientProof) else {
                NSLog("SHARE_IPC rejected invalid client auth proof")
                throw ShareSessionError.unexpected
            }
            authState = .authenticated
            NSLog("SHARE_IPC authenticated peer")
        case .statusRequest:
            guard case .authenticated = authState, pending == nil else { throw ShareSessionError.unexpected }
            send(.statusResponse, try JSONEncoder().encode(statusProvider()))
        case .shareRequest:
            guard case .authenticated = authState, pending == nil else { throw ShareSessionError.unexpected }
            let request = try JSONDecoder().decode(ShareSubmitRequest.self, from: frame.payload)
            try handleShare(request)
        case .uploadChunk:
            guard case .authenticated = authState,
                  let upload = pending,
                  let (index, data) = decodeUploadChunk(frame.payload),
                  let target = upload.targets[index],
                  !data.isEmpty else {
                throw ShareSessionError.unexpected
            }
            let size = Int64(data.count)
            guard target.bytesWritten + size <= target.expectedSize,
                  target.bytesWritten + size <= ShareIPC.maxStreamedFileBytes,
                  upload.totalBytes + size <= ShareIPC.maxStreamedFileBytes * 2 else {
                discardPendingUpload()
                throw ShareSessionError.invalid("Shared file exceeds declared size limit")
            }
            try target.handle.write(contentsOf: data)
            target.bytesWritten += size
            upload.totalBytes += size
        case .uploadFinish:
            guard case .authenticated = authState, let upload = pending else { throw ShareSessionError.unexpected }
            let finish = try JSONDecoder().decode(ShareUploadFinishRequest.self, from: frame.payload)
            guard finish.uploadToken == upload.token else { throw ShareSessionError.unexpected }
            guard upload.targets.values.allSatisfy({ $0.bytesWritten == $0.expectedSize }) else {
                discardPendingUpload()
                throw ShareSessionError.invalid("Incomplete file upload")
            }
            do {
                for target in upload.targets.values { try target.handle.close() }
            } catch {
                discardPendingUpload()
                throw ShareSessionError.invalid("Could not finalize uploaded file")
            }
            pending = nil
            let orderedURLs = upload.targets.keys.sorted().compactMap { upload.targets[$0]?.url }
            let temps = Set(orderedURLs)
            let resolved = ResolvedShareRequest(
                targetDeviceID: upload.targetDeviceID,
                fileURLs: orderedURLs,
                tempFileURLs: temps,
                webURLs: upload.webURLs,
                texts: upload.texts
            )
            send(.shareResponse, try JSONEncoder().encode(shareHandler(resolved)))
        case .authChallenge, .statusResponse, .shareResponse:
            throw ShareSessionError.unexpected
        }
    }

    private func handleShare(_ request: ShareSubmitRequest) throws {
        guard (1...ShareIPC.maxItemsPerShare).contains(request.items.count) else {
            throw ShareSessionError.invalid("Unsupported number of shared items")
        }
        if let id = request.targetDeviceID, UUID(uuidString: id) == nil {
            throw ShareSessionError.invalid("Invalid target device")
        }
        var uploads: [Int: (name: String, size: Int64)] = [:]
        var webURLs: [String] = []
        var texts: [String] = []
        var declared: Int64 = 0

        for (index, item) in request.items.enumerated() {
            switch item.kind {
            case .streamedFile:
                guard let size = item.size, size >= 0, size <= ShareIPC.maxStreamedFileBytes else {
                    throw ShareSessionError.invalid("Shared file exceeds 512 MB limit")
                }
                let (nextDeclared, overflow) = declared.addingReportingOverflow(size)
                guard !overflow, nextDeclared <= ShareIPC.maxStreamedFileBytes * 2 else {
                    throw ShareSessionError.invalid("Shared files exceed total size limit")
                }
                declared = nextDeclared
                uploads[index] = (item.displayName ?? "SharedFile", size)
            case .webURL:
                guard let raw = item.url, let valid = SharePathClassifier.validatedWebURL(raw) else {
                    throw ShareSessionError.invalid("Unsupported web link")
                }
                webURLs.append(valid)
            case .text:
                if let text = item.text, !text.isEmpty { texts.append(text) }
            }
        }
        guard !uploads.isEmpty || !webURLs.isEmpty || !texts.isEmpty else {
            throw ShareSessionError.invalid("Nothing to share")
        }

        if uploads.isEmpty {
            let resolved = ResolvedShareRequest(
                targetDeviceID: request.targetDeviceID,
                fileURLs: [],
                tempFileURLs: [],
                webURLs: webURLs,
                texts: texts
            )
            send(.shareResponse, try JSONEncoder().encode(shareHandler(resolved)))
            return
        }

        let token = UUID().uuidString.lowercased()
        let stagingDir = shareIncomingStagingRoot.appendingPathComponent(token, isDirectory: true)
        var targets: [Int: UploadTarget] = [:]
        do {
            try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
            let indices = uploads.keys.sorted()
            for index in indices {
                guard let entry = uploads[index] else { continue }
                let name = SharePathClassifier.sanitizeFileName(entry.name)
                let url = Self.uniqueURL(stagingDir.appendingPathComponent(name))
                FileManager.default.createFile(atPath: url.path, contents: nil)
                let handle = try FileHandle(forWritingTo: url)
                targets[index] = UploadTarget(url: url, handle: handle, expectedSize: entry.size)
            }
            pending = PendingUpload(
                token: token, targetDeviceID: request.targetDeviceID, stagingDir: stagingDir,
                targets: targets, webURLs: webURLs, texts: texts
            )
            let response = ShareSubmitResponse(
                status: .needUpload, message: "Upload required", uploadIndices: indices, uploadToken: token
            )
            send(.shareResponse, try JSONEncoder().encode(response))
        } catch {
            targets.values.forEach { try? $0.handle.close() }
            try? FileManager.default.removeItem(at: stagingDir)
            throw ShareSessionError.invalid("Could not prepare staging directory")
        }
    }

    private func rejectAndClose(_ message: String) {
        discardPendingUpload()
        guard let payload = try? JSONEncoder().encode(ShareSubmitResponse(status: .rejected, message: message)) else {
            close()
            return
        }
        connection.send(content: ShareIPCFrame(kind: .shareResponse, payload: payload).encode(),
                        completion: .contentProcessed { [weak self] _ in
            Task { @MainActor [weak self] in self?.close() }
        })
    }

    private func send(_ kind: ShareIPCFrameKind, _ payload: Data) {
        guard !closed else { return }
        connection.send(content: ShareIPCFrame(kind: kind, payload: payload).encode(),
                        completion: .contentProcessed { [weak self] error in
            if error != nil { Task { @MainActor [weak self] in self?.close() } }
        })
    }

    private static func uniqueURL(_ requested: URL) -> URL {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: requested.path) else { return requested }
        let ext = requested.pathExtension
        let stem = requested.deletingPathExtension().lastPathComponent
        for n in 2...1_000 {
            let name = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            let candidate = requested.deletingLastPathComponent().appendingPathComponent(name)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
        }
        return requested.deletingLastPathComponent().appendingPathComponent(UUID().uuidString.lowercased())
    }
}
