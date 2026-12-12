import AppKit
import BridgeyShareCore
import SwiftUI

@MainActor
final class ShareSheetModel: ObservableObject {
    enum Phase: Equatable {
        case loading
        case ready
        case sending(Double?)
        case completed(String)
        case error(String)
    }

    @Published var phase = Phase.loading
    @Published var devices: [ShareDeviceSnapshot] = []
    @Published var selectedID: String?
    @Published var items: [ExtractedShareItem] = []
    @Published var skippedFoldersCount = 0
    var inputItems: [Any] = []
    var onComplete: () -> Void = {}
    var onCancel: () -> Void = {}
    private var authSession: ShareAuthSession?
    private var loadTask: Task<Void, Never>?
    private var submitTask: Task<Void, Never>?
    private var uploadCancellation: ShareUploadCancellation?
    private var closed = false

    var selectedDevice: ShareDeviceSnapshot? { devices.first { $0.id == selectedID } }

    var warning: String? {
        guard let device = selectedDevice else { return nil }
        if items.contains(.streamedFile), !device.filesAvailable {
            return "File transfer is turned off for \(device.name)"
        }
        if items.contains(.webURL), !(device.linksAvailable || device.clipboardAvailable) {
            return "Web links and clipboard are turned off for \(device.name)"
        }
        if items.contains(.text), !(device.clipboardAvailable || device.filesAvailable) {
            return "Clipboard is turned off for \(device.name)"
        }
        return nil
    }

    var canSend: Bool { phase == .ready && selectedDevice != nil && warning == nil }

    func startLoad() {
        loadTask?.cancel()
        loadTask = Task { await load() }
    }

    func load() async {
        guard !closed else { return }
        ShareItemExtractor.cleanup(items)
        phase = .loading
        let extracted = await ShareItemExtractor.extract(from: inputItems)
        guard !closed, !Task.isCancelled else {
            ShareItemExtractor.cleanup(extracted.items)
            return
        }
        items = extracted.items
        skippedFoldersCount = extracted.skippedFoldersCount
        guard !items.isEmpty else {
            phase = .error(skippedFoldersCount > 0
                ? "Folders can’t be sent yet. Share files instead."
                : "Bridgey can’t send this item.")
            return
        }
        let cancellation = ShareUploadCancellation()
        uploadCancellation = cancellation
        let result = await ShareIPCClient.fetchStatus(autoLaunch: true, cancellation: cancellation)
        if uploadCancellation === cancellation {
            uploadCancellation = nil
        }
        guard !closed, !Task.isCancelled, !cancellation.isCancelled else { return }
        switch result {
        case let .success((status, session)):
            authSession = session
            devices = status.devices
            selectedID = status.devices.first(where: \.selected)?.id
                ?? status.devices.first(where: \.connected)?.id
                ?? status.devices.first?.id
            phase = .ready
        case .failure(.hostUnverifiable):
            phase = .error("Sharing isn’t available because macOS couldn’t verify Bridgey. Move Bridgey.app to /Applications and try again.")
        case .failure(.authenticationFailed):
            phase = .error("Couldn’t verify Bridgey. Reopen Bridgey and try again.")
        case .failure(.cancelled):
            break
        case .failure:
            phase = .error("Couldn’t reach Bridgey. Open Bridgey and try again.")
        }
    }

    func send() {
        guard canSend, !closed, let id = selectedID, let session = authSession else { return }
        phase = .sending(nil)
        let snapshot = items
        let cancellation = ShareUploadCancellation()
        uploadCancellation = cancellation
        submitTask?.cancel()
        submitTask = Task { [self] in
            let result = await ShareIPCClient.submit(
                session: session,
                items: snapshot,
                targetDeviceID: id,
                cancellation: cancellation
            ) { [weak self] value in
                Task { @MainActor [weak self] in
                    if let self, !self.closed, case .sending = self.phase {
                        self.phase = .sending(value)
                    }
                }
            }
            if self.uploadCancellation === cancellation {
                self.uploadCancellation = nil
            }
            guard !self.closed, !cancellation.isCancelled, !Task.isCancelled else { return }
            switch result {
            case let .success(response) where response.status != .rejected:
                self.phase = .completed(response.message)
                try? await Task.sleep(nanoseconds: 550_000_000)
                guard !self.closed, !Task.isCancelled else { return }
                self.finish()
            case let .success(response):
                self.phase = .error(response.message)
            case .failure(.readFailed):
                self.phase = .error("Couldn’t read the selected file.")
            case .failure(.hostUnverifiable):
                self.phase = .error("Sharing isn’t available because macOS couldn’t verify Bridgey. Move Bridgey.app to /Applications and try again.")
            case .failure(.authenticationFailed):
                self.phase = .error("Couldn’t verify Bridgey. Reopen Bridgey and try again.")
            case .failure(.cancelled):
                break
            case .failure:
                self.phase = .error("Couldn’t reach Bridgey. Open Bridgey and try again.")
            }
        }
    }

    func finish() {
        guard !closed else { return }
        closed = true
        submitTask = nil
        ShareItemExtractor.cleanup(items)
        onComplete()
    }

    func cancel() {
        guard !closed else { return }
        closed = true
        loadTask?.cancel()
        loadTask = nil
        uploadCancellation?.cancel()
        uploadCancellation = nil
        let activeSubmit = submitTask
        submitTask?.cancel()
        submitTask = nil
        let snapshot = items
        if let activeSubmit {
            Task {
                await activeSubmit.value
                ShareItemExtractor.cleanup(snapshot)
            }
        } else {
            ShareItemExtractor.cleanup(snapshot)
        }
        onCancel()
    }

    func cancelIfActive() {
        guard !closed else { return }
        cancel()
    }
}

struct ShareSheetView: View {
    @ObservedObject var model: ShareSheetModel

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Button("Cancel") { model.cancel() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Send") { model.send() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canSend)
            }
        }
        .padding(16)
        .frame(width: 360, height: 320)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: Bundle.main.image(forResource: "Bridgey")
                  ?? NSImage(systemSymbolName: "link.circle.fill", accessibilityDescription: nil) ?? NSImage())
                .resizable().frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text("Send with Bridgey").font(.headline)
                if !model.items.isEmpty {
                    Label(model.items.summaryTitle, systemImage: model.items.summarySymbol)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView("Looking for devices…").controlSize(.small)
        case .ready:
            if model.devices.isEmpty {
                VStack(spacing: 10) {
                    Text("No paired Android devices").foregroundStyle(.secondary)
                    Button("Open Bridgey") { ShareIPCClient.openBridgey() }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(model.devices) { device in deviceRow(device) }
                        }
                    }
                    if model.skippedFoldersCount > 0 {
                        Label("Folders were skipped. Only files can be sent.", systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let warning = model.warning {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
            }
        case let .sending(progress):
            VStack(spacing: 10) {
                if let progress { ProgressView(value: progress) } else { ProgressView() }
                Text("Sending to \(model.selectedDevice?.name ?? "Android")…").font(.caption).foregroundStyle(.secondary)
            }
        case let .completed(message):
            VStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 32)).foregroundStyle(.green)
                Text(message).font(.caption).multilineTextAlignment(.center)
            }
        case let .error(message):
            VStack(spacing: 10) {
                Text(message).multilineTextAlignment(.center).foregroundStyle(.secondary)
                HStack {
                    Button("Retry") { model.startLoad() }
                    Button("Open Bridgey") { ShareIPCClient.openBridgey() }
                }
            }
        }
    }

    private func deviceRow(_ device: ShareDeviceSnapshot) -> some View {
        let selected = device.id == model.selectedID
        return HStack(spacing: 10) {
            Circle().fill(device.connected ? Color.green : Color.secondary.opacity(0.5)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(device.name).lineLimit(1)
                Text(device.connected ? "Connected" : "Offline · will queue").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
        }
        .padding(8)
        .background(selected ? Color.accentColor.opacity(0.14) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.selectedID = device.id; model.send() }
        .onTapGesture { model.selectedID = device.id }
    }
}

@objc(BridgeyShareViewController)
final class ShareViewController: NSViewController {
    private let model = ShareSheetModel()

    override func loadView() {
        let host = NSHostingView(rootView: ShareSheetView(model: model))
        host.frame = NSRect(x: 0, y: 0, width: 360, height: 320)
        view = host
        preferredContentSize = NSSize(width: 360, height: 320)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        model.inputItems = extensionContext?.inputItems ?? []
        model.onComplete = { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
        }
        model.onCancel = { [weak self] in
            self?.extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
        }
        model.startLoad()
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        model.cancelIfActive()
    }
}
