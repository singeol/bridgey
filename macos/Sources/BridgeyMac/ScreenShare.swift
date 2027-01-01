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
    var peer: String { session?.peerName ?? "" }

    func bind(_ current: Session?) {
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
    }

    private func reset() {
        capture?.stop()
        capture = nil
        image = nil
        waiting = false
        next = 0
        token = ""
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        phase = session == nil ? .off : .ready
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
        guard phase == .ready else { panel?.orderFrontRegardless(); return }
        begin(.confirm, UUID().uuidString.lowercased())
    }

    private func begin(_ mode: Phase, _ id: String) {
        phase = mode
        token = id
        showPanel()
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            guard let self, self.token == id, self.phase != .viewing, self.phase != .sending else { return }
            self.stop()
        }
    }

    func approve() {
        if phase == .invited {
            phase = .viewing
            showPanel()
            send("accept")
        } else if phase == .confirm {
            phase = .offered
            send("offer")
        }
    }

    func receive(_ m: PairingMessage, from current: Session) {
        guard session === current, current.id == m.sessionId,
              let id = m.transferId, UUID(uuidString: id)?.uuidString.lowercased() == id else { return }
        if m.kind == "screen.offer" {
            if phase == .ready { begin(.invited, id) }
            else if id != token { send("stop", id: id) }
            return
        }
        guard token == id else { return }
        switch m.kind {
        case "screen.stop": reset()
        case "screen.accept" where phase == .offered:
            phase = .sending
            startDisplay(id)
        case "screen.ack" where phase == .sending && waiting && m.sequence == next:
            waiting = false
            next += 1
        case "screen.frame" where phase == .viewing && m.sequence == next:
            guard let data = m.block, let decoded = Self.decode(data) else { stop(); return }
            image = decoded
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
        let stream = DisplayStream { [weak self] bytes in
            DispatchQueue.main.async {
                guard let self, self.phase == .sending, self.token == id else { return }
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
                guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
                    failed()
                    return
                }
                try await stream.start(display)
                if capture !== stream { stream.stop() }
            } catch {
                if capture === stream { failed() }
            }
        }
    }

    private func failed() {
        send("stop")
        capture?.stop()
        capture = nil
        phase = .failed
    }

    private func showPanel() {
        let window = panel ?? NSPanel(contentRect: .zero, styleMask: [.titled, .nonactivatingPanel],
                                      backing: .buffered, defer: false)
        window.title = "Bridgey"
        window.level = .floating
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ScreenPanel(share: self))
        window.setContentSize(phase == .viewing ? NSSize(width: 480, height: 540) : NSSize(width: 370, height: 188))
        if panel == nil || phase == .viewing { window.center() }
        panel = window
        window.orderFrontRegardless()
    }
}

struct ScreenButton: View {
    @ObservedObject var share: ScreenShare
    var body: some View {
        if share.phase != .off {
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
            case .confirm:
                Text(L10n.text("ui.mac_screen_warning", fallback: "Share the entire main display?"))
                Button(L10n.text("ui.screen_start", fallback: "Start sharing"), action: share.approve)
            case .invited:
                Button(L10n.text("ui.screen_view", fallback: "View shared screen"), action: share.approve)
            case .viewing:
                if let image = share.image {
                    Image(nsImage: image).resizable().scaledToFit()
                } else { ProgressView() }
            case .offered: Text(L10n.text("ui.screen_wait", fallback: "Waiting for the other device…"))
            case .sending: Text(L10n.text("ui.screen_sending", fallback: "Sharing your screen")).foregroundStyle(.red)
            case .failed: Text(L10n.text("ui.mac_screen_error", fallback: "Check Screen Recording access."))
            default: EmptyView()
            }
            Button(L10n.text("ui.screen_stop", fallback: "Stop"), role: .destructive, action: share.stop)
                .buttonStyle(.borderedProminent)
        }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private final class DisplayStream: NSObject, SCStreamOutput, SCStreamDelegate {
    private let queue = DispatchQueue(label: "dev.bridgey.screen")
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let deliver: (Data?) -> Void
    private var stream: SCStream?

    init(deliver: @escaping (Data?) -> Void) { self.deliver = deliver }

    @MainActor func start(_ display: SCDisplay) async throws {
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        let ratio = min(1.0, 800.0 / Double(max(display.width, display.height)))
        config.width = max(2, Int(Double(display.width) * ratio) & ~1)
        config.height = max(2, Int(Double(display.height) * ratio) & ~1)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 4)
        config.queueDepth = 3
        config.capturesAudio = false
        let live = SCStream(filter: filter, configuration: config, delegate: self)
        stream = live
        try live.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await live.startCapture()
    }

    @MainActor func stop() {
        guard let live = stream else { return }
        stream = nil
        live.stopCapture { _ in }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) { deliver(nil) }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isValid, let buffer = sample.imageBuffer,
              let metadata = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              metadata.first?[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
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
