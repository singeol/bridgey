import AppKit
import CoreImage
import ImageIO
import ScreenCaptureKit
import SwiftUI

// View-only display sharing. A remote offer can open a viewing prompt only.
@MainActor
final class ScreenShare: ObservableObject {
    enum Phase { case off, ready, confirm, invited, offered, sending, viewing, failed }
    @Published private(set) var phase: Phase = .off
    @Published private(set) var image: NSImage?
    private weak var session: Session?
    private var token = ""
    private var next: Int64 = 0
    private var waiting = false
    private var capture: DisplayStream?
    private var panel: NSPanel?
    private let indicator = ScreenSharingIndicator()
    private(set) var approved: ShareTarget?
    private var canvas = ShareCanvas()
    private var chooser: UUID?
    @Published private(set) var missingSource = false
    var peer: String { session?.peerName ?? "" }

    @Published var preset: VideoPreset = .speed
    @Published private(set) var hevc = false
    @Published private(set) var retryJPEG = false
    @Published private(set) var codecError = false
    @Published private(set) var fps: Int?
    private var displayed = 0
    private var peerVideo = false
    var canSendVideo: Bool { peerVideo && !retryJPEG && HEVC.canEncode }
    private var window = VideoWindow(.speed)
    private var assembly = VideoUnit.Assembly()
    private var decoder: HEVCDecoder?
    private var decoding = 0
    private let decodeQueue = DispatchQueue(label: "dev.bridgey.screen.decode")
    private var now: Int64 { Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) }

    func bind(_ current: Session?, video: Bool = false) {
        guard let current, current.bluetooth == nil, current.relay == nil,
              current.localConfirmed, current.remoteConfirmed, current.channel != nil else {
            reset()
            session = nil
            phase = .off
            return
        }
        guard current !== session else { return }
        reset()
        session = current
        phase = .ready
        retryJPEG = false
        peerVideo = video
    }

    private func reset() {
        capture?.stop()
        capture = nil
        image = nil
        displayed = 0
        fps = nil
        decoder = nil
        decoding = 0
        hevc = false
        assembly = VideoUnit.Assembly()
        window = VideoWindow(preset)
        waiting = false
        next = 0
        token = ""
        approved = nil
        canvas = ShareCanvas()
        missingSource = false
        indicator.hide()
        closePanel()
        phase = session == nil ? .off : .ready
    }

    private func closePanel() {
        chooser = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    private func send(_ kind: String, sequence: Int64? = nil, data: Data? = nil, id: String? = nil) {
        guard let session else { return }
        session.send(PairingMessage(kind: "screen." + kind, sessionId: session.id,
            messageId: UUID().uuidString.lowercased(), transferId: id ?? token, sequence: sequence, block: data))
    }

    func stop() {
        if !token.isEmpty && phase != .confirm && phase != .failed { send("stop") }
        reset()
    }

    func prompt() {
        if phase == .sending {
            if let panel { panel.makeKeyAndOrderFront(nil) } else { showControls() }
            return
        }
        guard phase == .ready else { panel?.orderFrontRegardless(); return }
        begin(.confirm, UUID().uuidString.lowercased())
    }

    private func showControls() {
        guard let approved else { return }
        indicator.show(target: approved, change: { [weak self] in self?.changeSource() },
                       stop: { [weak self] in self?.stop() })
    }

    func changeSource() {
        guard phase == .sending, approved != nil else { return }
        if let panel { panel.makeKeyAndOrderFront(nil); return }
        // Keep the accepted session and sequence numbers, but freeze the viewer
        // before any private previews are requested on this Mac.
        capture?.stop()
        capture = nil
        indicator.hide()
        showPanel()
    }

    func cancelChooser(_ id: UUID) {
        guard chooser == id else { return }
        guard phase == .sending else { stop(); return }
        closePanel()
        showControls()
        startDisplay(token)
    }

    func choose(_ target: ShareTarget, from id: UUID) {
        guard chooser == id, phase == .confirm || phase == .sending else { return }
        approved = target
        closePanel()
        if phase == .sending {
            showControls()
            startDisplay(token)
        } else {
            phase = .offered
            showPanel()
            hevc = canSendVideo
            window = VideoWindow(preset)
            send(hevc ? "hevc.offer" : "offer")
            expireOffer(token)
        }
    }

    private func begin(_ mode: Phase, _ id: String) {
        phase = mode
        token = id
        codecError = false
        showPanel()
        if mode == .invited { expireOffer(id) }
    }

    private func expireOffer(_ id: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            guard let self, self.token == id, self.phase == .invited || self.phase == .offered else { return }
            self.stop()
        }
    }

    // The viewer may be open while Android is still waiting for local consent.
    private func present(_ frame: NSImage) {
        if image == nil { measure(token, since: now) }
        displayed += 1
        image = frame
    }

    private func measure(_ id: String, since: Int64) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.token == id, self.phase == .viewing else { return }
            let end = self.now
            let elapsed = max(1, end - since)
            self.fps = Int((Int64(self.displayed) * 1000 + elapsed / 2) / elapsed)
            self.displayed = 0
            self.measure(id, since: end)
        }
    }

    func approve() {
        if phase == .invited {
            phase = .viewing
            showPanel()
            if hevc { decoder = HEVCDecoder() }
            send(hevc ? "hevc.accept" : "accept")
        }
    }

    func receive(_ m: PairingMessage, from current: Session) {
        guard session === current, current.id == m.sessionId,
              let id = m.transferId, UUID(uuidString: id)?.uuidString.lowercased() == id else { return }
        if m.kind == "screen.offer" || m.kind == "screen.hevc.offer" {
            if phase == .ready {
                hevc = m.kind == "screen.hevc.offer"
                if hevc && !HEVC.canDecode { send("hevc.failed", id: id); reset(); return }
                begin(.invited, id)
            }
            else if id != token { send("stop", id: id) }
            return
        }
        if hevc && token == id && m.kind == "screen.frame" && phase == .viewing && m.sequence != next {
            videoFailure()
            return
        }
        guard token == id else { return }
        switch m.kind {
        case "screen.stop": reset()
        case "screen.hevc.failed" where hevc:
            videoFailure(notifyPeer: false)
        case "screen.accept", "screen.hevc.accept":
            guard phase == .offered, hevc == (m.kind == "screen.hevc.accept") else { return }
            phase = .sending
            closePanel()
            showControls()
            startDisplay(id)
        case "screen.ack" where phase == .sending && hevc:
            guard let seq = m.sequence, window.waiting(seq) else { return }
            window.ack(seq, now: now)
            capture?.adjust(window.bitrate, key: window.needsKey)
        case "screen.ack" where phase == .sending && waiting && m.sequence == next:
            waiting = false
            next += 1
        case "screen.frame" where phase == .viewing && m.sequence == next:
            if hevc {
                do {
                    guard let part = m.block, let decoder, decoding < 4 else { throw VideoError.invalid }
                    guard let unit = try assembly.append(part) else { return }
                    let seq = next
                    next += 1
                    decoding += 1
                    decodeQueue.async { [weak self] in
                        let decoded = try? decoder.decode(unit, sequence: seq)
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.decoder === decoder, self.token == id else { return }
                            self.decoding -= 1
                            guard let decoded else { self.videoFailure(); return }
                            self.present(NSImage(cgImage: decoded, size: .zero))
                            self.send("ack", sequence: seq)
                        }
                    }
                } catch { videoFailure() }
                return
            }
            guard let data = m.block, let decoded = Self.decode(data) else { stop(); return }
            present(decoded)
            send("ack", sequence: next)
            next += 1
        default: break
        }
    }

    static func decode(_ data: Data) -> NSImage? {
        guard data.count <= BlockFrame.maximum, let src = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(src) as String? == "public.jpeg",
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, (1...1024).contains(w),
              let h = props[kCGImagePropertyPixelHeight] as? Int, (1...1024).contains(h),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return NSImage(cgImage: cg, size: .zero)
    }

    private func startDisplay(_ id: String) {
        let generation = UUID()
        let stream = DisplayStream(generation: generation, preset: hevc ? preset : nil, video: { [weak self] unit, key in
            DispatchQueue.main.async {
                guard let self, self.capture?.generation == generation, self.phase == .sending, self.token == id, self.hevc else { return }
                guard let unit else { self.videoFailure(); return }
                let seq = self.next
                guard self.window.admit(seq, key: key, now: self.now) else {
                    self.capture?.adjust(self.window.bitrate, key: true)
                    return
                }
                guard let parts = try? unit.parts() else { self.videoFailure(); return }
                for part in parts { self.send("frame", sequence: seq, data: part) }
                self.next += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                    guard let self, self.token == id, self.window.waiting(seq) else { return }
                    self.videoFailure()
                }
            }
        }) { [weak self] bytes in
            DispatchQueue.main.async {
                guard let self, self.capture?.generation == generation, self.phase == .sending, self.token == id else { return }
                guard let bytes else { self.failed(); return }
                if self.waiting { return }
                self.waiting = true
                let seq = self.next
                self.send("frame", sequence: seq, data: bytes)
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                    guard let self, self.token == id, self.waiting, self.next == seq else { return }
                    self.stop()
                }
            }
        }
        capture = stream
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard capture === stream, phase == .sending, token == id else { return }
                guard let source = approved?.resolve(in: content) else {
                    failed(missing: true)
                    return
                }
                guard let size = canvas.size(for: source.size, edge: hevc ? preset.edge : 800) else {
                    failed(missing: true)
                    return
                }
                try await stream.start(filter: source.filter, size: size)
                if capture !== stream { stream.stop() }
            } catch {
                if capture === stream { failed() }
            }
        }
    }

    private func videoFailure(notifyPeer: Bool = true) {
        if notifyPeer { send("hevc.failed") }
        retryJPEG = true
        reset()
        phase = .failed
        codecError = true
        showPanel()
    }

    private func failed(missing: Bool = false) {
        if phase == .sending { send("stop") }
        reset()
        missingSource = missing
        phase = .failed
        showPanel()
    }

    private func showPanel() {
        let window = panel ?? NSPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
        window.title = "Bridgey"
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        if phase == .confirm || phase == .sending {
            let id = UUID()
            chooser = id
            window.contentView = FirstClickHostingView(rootView: ScreenSourcePicker(share: self, id: id))
            let bounds = NSScreen.main?.visibleFrame.size ?? NSSize(width: 720, height: 640)
            window.setContentSize(NSSize(width: min(708, bounds.width - 32), height: min(562, bounds.height - 70)))
        } else {
            window.contentView = NSHostingView(rootView: ScreenPanel(share: self))
            window.setContentSize(phase == .viewing ? NSSize(width: 480, height: 540) : NSSize(width: 380, height: 210))
        }
        if panel == nil || phase == .viewing { window.center() }
        panel = window
        if chooser != nil { window.makeKeyAndOrderFront(nil) }
        window.orderFrontRegardless()
    }
}

struct ScreenButton: View {
    @ObservedObject var share: ScreenShare
    var body: some View {
        if share.phase != .off && share.phase != .sending {
            Button(action: share.prompt) {
                Label(L10n.text("ui.screen_share", fallback: "Share screen"), systemImage: "rectangle.on.rectangle")
            }
        }
    }
}

private struct ScreenPanel: View {
    @ObservedObject var share: ScreenShare
    var body: some View {
        VStack(spacing: 12) {
            Label(share.peer, systemImage: "display").font(.headline).lineLimit(1)
            switch share.phase {
            case .invited:
                Button(L10n.text("ui.screen_view", fallback: "View shared screen"), action: share.approve)
            case .viewing:
                if let image = share.image {
                    Text((share.hevc ? "H.265" : "JPEG") + (share.fps.map { " · \($0) FPS" } ?? ""))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    Image(systemName: "hand.tap").font(.largeTitle).foregroundStyle(.secondary)
                        .accessibilityHidden(true).padding(.top, 8)
                    Text(L10n.format("ui.mac_screen_phone_start",
                        fallback: "On your phone, tap “%@” in Bridgey and approve the Android prompt.",
                        L10n.text("ui.screen_start", fallback: "Start sharing")))
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 320).padding(.bottom, 8)
                }
            case .offered:
                Text(L10n.format("ui.screen_wait", fallback: "On your phone, open Bridgey and tap “%@”.",
                                 L10n.text("ui.screen_view", fallback: "View shared screen")))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            case .failed:
                if share.missingSource {
                    Text(L10n.text("ui.mac_no_source", fallback: "Source unavailable. Choose again."))
                } else {
                    Text(share.codecError ? L10n.text("ui.video_retry", fallback: "Video unavailable. Start sharing again to use JPEG.")
                        : L10n.text("ui.mac_screen_error", fallback: "Check Screen Recording access."))
                }
            default: EmptyView()
            }
            if share.phase == .viewing {
                StopSharingButton(stop: share.stop)
            } else {
                Button(L10n.text("ui.cancel", fallback: "Cancel"), action: share.stop)
            }
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// SCStream lifecycle stays on MainActor. After start the serial output queue
// exclusively owns the VT encoder, including adjustment and shutdown.
private final class DisplayStream: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.bridgey.screen")
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let deliver: (Data?) -> Void
    private var stream: SCStream?

    private let preset: VideoPreset?
    private let video: (VideoUnit?, Bool) -> Void
    private var encoder: HEVCEncoder?

    let generation: UUID

    init(generation: UUID, preset: VideoPreset?, video: @escaping (VideoUnit?, Bool) -> Void, deliver: @escaping (Data?) -> Void) {
        self.generation = generation
        self.preset = preset
        self.video = video
        self.deliver = deliver
    }

    func adjust(_ rate: Int, key: Bool) {
        queue.async { [weak self] in
            do { try self?.encoder?.update(rate, key: key) } catch { self?.video(nil, false) }
        }
    }

    @MainActor func start(filter: SCContentFilter, size: (width: Int, height: Int)) async throws {
        let config = SCStreamConfiguration()
        config.width = size.width
        config.height = size.height
        config.scalesToFit = true
        if #available(macOS 14, *) {
            config.preservesAspectRatio = true
            config.ignoreShadowsSingleWindow = true
        }
        if #available(macOS 14.2, *) { config.includeChildWindows = false }
        config.minimumFrameInterval = CMTime(value: 1, timescale: preset == nil ? 4 : 30)
        config.queueDepth = 3
        config.capturesAudio = false
        if let preset {
            do {
                encoder = try HEVCEncoder(width: config.width, height: config.height, bitrate: preset.ceiling)
            } catch { video(nil, false); return }
        }
        let live = SCStream(filter: filter, configuration: config, delegate: self)
        stream = live
        try live.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await live.startCapture()
    }

    @MainActor func stop() {
        guard let live = stream else { return }
        stream = nil
        live.stopCapture { _ in }
        queue.async { [weak self] in self?.encoder = nil }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { deliver(nil) }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid, let buffer = sample.imageBuffer,
              let metadata = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              metadata.first?[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
        if let preset {
            guard let encoder, max(CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer)) <= preset.edge else { return }
            do { try encoder.encode(buffer, time: sample.presentationTimeStamp, output: video) }
            catch { video(nil, false) }
            return
        }
        let image = CIImage(cvPixelBuffer: buffer)
        guard image.extent.width <= 1024, image.extent.height <= 1024,
              let cg = context.createCGImage(image, from: image.extent) else { return }
        let rep = NSBitmapImageRep(cgImage: cg)
        for q in [0.65, 0.4, 0.2] {
            if let data = rep.representation(using: .jpeg, properties: [.compressionFactor: q]),
               data.count <= BlockFrame.maximum {
                deliver(data)
                return
            }
        }
    }
}
