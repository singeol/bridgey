import AppKit
import ScreenCaptureKit
import SwiftUI

// The snapshot and all thumbnails belong only to the local picker. Dismissing
// it releases them. Only the source and local display IDs leave the picker.
struct ScreenSourcePicker: View {
    @ObservedObject var share: ScreenShare
    let id: UUID
    @State private var choices: [ShareSource] = []
    @State private var selected: ShareTarget?
    @State private var snapshot: SCShareableContent?
    @State private var refresh = UUID()
    @State private var failed = false
    @State private var query = ""
    @State private var displays = false

    private var changing: Bool { share.phase == .sending }
    private var options: [ShareSource] {
        ShareSource.filtered(choices, displays: displays, query: query)
    }
    private var valid: Bool { ShareSource.permits(selected, in: options) }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            GeometryReader { area in
                gallery.frame(width: area.size.width, height: area.size.height)
            }
            .background(Color(nsColor: .controlBackgroundColor))
            .clipped()
            Divider()
            footer.fixedSize(horizontal: false, vertical: true)
        }
        .task(id: refresh) { await load() }
    }

    private var header: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: changing ? "pause.fill" : "rectangle.on.rectangle")
                    .font(.title2).foregroundStyle(Color.accentColor)
                    .frame(width: 38, height: 38).background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 3) {
                    Text(changing ? L10n.text("ui.mac_change_title", fallback: "Change what you share")
                         : L10n.text("ui.screen_share", fallback: "Share screen")).font(.title3.bold())
                    Label(share.peer, systemImage: "iphone").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                Button { refresh = UUID() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless)
                    .help(L10n.text("ui.mac_sources_refresh", fallback: "Refresh windows"))
                    .accessibilityLabel(L10n.text("ui.mac_sources_refresh", fallback: "Refresh windows"))
            }
            HStack(spacing: 12) {
                Picker("", selection: Binding(get: { displays }, set: { displays = $0; selected = nil })) {
                    Text(L10n.text("ui.mac_windows", fallback: "Windows")).tag(false)
                    Text(L10n.text("ui.mac_displays", fallback: "Displays")).tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).frame(maxWidth: 270)
                Spacer(minLength: 0)
                if !displays {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField(L10n.text("ui.mac_find_window", fallback: "Find a window"), text: $query).textFieldStyle(.plain)
                        if !query.isEmpty {
                            Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).help(L10n.text("ui.clearSearch", fallback: "Clear search"))
                        }
                    }
                    .padding(7).frame(maxWidth: 210)
                    .background(.secondary.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                }
            }.frame(height: 30)
        }.padding(.horizontal, 20).padding(.vertical, 12)
    }

    @ViewBuilder private var gallery: some View {
        if failed {
            Text(L10n.text("ui.mac_screen_error", fallback: "Check Screen Recording access."))
                .multilineTextAlignment(.center).padding()
        } else if let snapshot {
            if options.isEmpty {
                Text(displays ? L10n.text("ui.mac_no_source", fallback: "No display available.")
                     : L10n.text("ui.mac_empty_windows", fallback: "No matching windows")).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: displays ? 250 : 193), spacing: 14)], spacing: 15) {
                        ForEach(options) { source in
                            SourceTile(source: source, snapshot: snapshot, selected: selected == source.id) {
                                selected = source.id
                            }
                        }
                    }.padding(20)
                }.id(refresh).id(displays)
            }
        } else { ProgressView() }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 7) {
            if changing {
                Label(L10n.text("ui.mac_share_paused", fallback: "Paused. Your phone still shows the last frame."),
                      systemImage: "pause.circle.fill").font(.callout).foregroundStyle(.secondary)
            }
            Label(hint, systemImage: valid && selected?.displayID != nil ? "exclamationmark.triangle" : "info.circle")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                if changing {
                    StopSharingButton(stop: share.stop)
                } else if share.canSendVideo {
                    Picker("H.265", selection: $share.preset) {
                        Text(L10n.text("ui.video_speed", fallback: "Speed")).tag(VideoPreset.speed)
                        Text(L10n.text("ui.video_quality", fallback: "Quality")).tag(VideoPreset.quality)
                    }.pickerStyle(.segmented).frame(maxWidth: 240)
                } else { Text("JPEG").font(.caption) }
                Spacer()
                Button(L10n.text("ui.cancel", fallback: "Cancel")) { share.cancelChooser(id) }
                    .keyboardShortcut(.cancelAction)
                Button(changing ? L10n.text("ui.mac_change_source", fallback: "Switch")
                       : L10n.text("ui.screen_start", fallback: "Start sharing")) {
                    if valid, let selected {
                        share.choose(selected, from: id, controlsDisplay: selected.controlsDisplay(in: snapshot))
                    }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(!valid || selected == share.approved)
            }.controlSize(.regular).padding(.top, 4)
        }.padding(.horizontal, 20).padding(.vertical, 12)
    }

    private var hint: String {
        guard valid else { return L10n.text("ui.mac_pick_window", fallback: "Choose a display or window.") }
        if selected?.displayID == nil { return L10n.text("ui.mac_window_warning", fallback: "Only the selected window will be visible.") }
        return L10n.text("ui.mac_screen_warning", fallback: "The whole display, including notifications, will be visible.")
    }

    @MainActor private func load() async {
        snapshot = nil
        choices = []
        failed = false
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
            guard !Task.isCancelled else { return }
            choices = ShareSource.list(content)
            if let approved = share.approved {
                displays = approved.displayID != nil
                selected = approved
            } else {
                selected = nil
            }
            snapshot = content
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}

private struct SourceTile: View {
    let source: ShareSource
    let snapshot: SCShareableContent
    let selected: Bool
    let select: () -> Void
    @State private var thumbnail: NSImage?
    @State private var hovered = false

    private var icon: NSImage? {
        guard case .window(_, let pid) = source.id else { return nil }
        return NSRunningApplication(processIdentifier: pid)?.icon
    }

    var body: some View {
        Button(action: select) {
            VStack(alignment: .leading, spacing: 8) {
                preview
                HStack(spacing: 8) {
                    if let icon {
                        Image(nsImage: icon).resizable().frame(width: 24, height: 24)
                    } else {
                        Image(systemName: source.symbol).font(.title3).foregroundStyle(Color.accentColor).frame(width: 24)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: source.title).font(.callout.weight(.semibold))
                        Text(verbatim: source.detail).font(.caption).foregroundStyle(.secondary)
                    }.lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }.padding(.horizontal, 3).padding(.bottom, 3)
            }
            .padding(6)
            .background(selected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(hovered ? 0.13 : 0.055),
                        in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(hovered ? 0.45 : 0.16),
                              lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(source.label)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task { await loadThumbnail() }
    }

    private var preview: some View {
        Rectangle().fill(Color.secondary.opacity(0.09))
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                if let thumbnail {
                    Image(nsImage: thumbnail).resizable().scaledToFit()
                } else if let icon {
                    Image(nsImage: icon).resizable().frame(width: 48, height: 48)
                } else {
                    Image(systemName: source.symbol).font(.largeTitle).foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill").font(.title2)
                        .symbolRenderingMode(.palette).foregroundStyle(.white, Color.accentColor)
                        .background(.white, in: Circle()).padding(6)
                }
            }
    }

    @MainActor private func loadThumbnail() async {
        guard #available(macOS 14, *), thumbnail == nil, !Task.isCancelled,
              let source = source.id.resolve(in: snapshot),
              let size = ShareTarget.captureSize(source.size, edge: 400) else { return }
        let config = SCStreamConfiguration()
        config.width = size.width
        config.height = size.height
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.preservesAspectRatio = true
        config.capturesAudio = false
        if #available(macOS 14.2, *) { config.includeChildWindows = false }
        if let frame = try? await SCScreenshotManager.captureImage(contentFilter: source.filter, configuration: config),
           !Task.isCancelled {
            thumbnail = NSImage(cgImage: frame, size: .zero)
        }
    }
}
