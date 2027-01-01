import AppKit
import SwiftUI

enum ScreenLayout {
    // Constrain the *outer* frame, including the title bar, to the display
    // containing the menu. That display can be above or left of the primary.
    static func frame(_ size: CGSize, in bounds: CGRect) -> CGRect {
        let inset = min(16, max(0, min(bounds.width, bounds.height) / 20))
        let usable = bounds.insetBy(dx: inset, dy: inset)
        let width = min(size.width, usable.width)
        let height = min(size.height, usable.height)
        return CGRect(x: (usable.midX - width / 2).rounded(), y: (usable.midY - height / 2).rounded(),
                      width: width, height: height)
    }

    static func image(_ content: CGSize, in size: CGSize) -> CGRect {
        guard min(content.width, content.height, size.width, size.height) > 0 else { return .zero }
        let scale = min(size.width / content.width, size.height / content.height)
        let width = content.width * scale, height = content.height * scale
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    // Only the image receives input. Discard gestures crossing the letterbox.
    static func gesture(from a: CGPoint, to b: CGPoint, in image: CGRect, seconds: Double) -> String? {
        guard !image.isEmpty, image.contains(a), image.contains(b),
              seconds.isFinite, (0...2).contains(seconds) else { return nil }
        func point(_ p: CGPoint) -> String {
            let x = Int(((p.x - image.minX) * 10000 / image.width).rounded())
            let y = Int(((p.y - image.minY) * 10000 / image.height).rounded())
            return "\(x),\(y)"
        }
        let tap = hypot(a.x - b.x, a.y - b.y) < 4
        let duration = tap ? 50 : min(450, max(90, Int(seconds * 1000)))
        return "\(point(a)),\(point(tap ? a : b)),\(duration)"
    }
}

struct PhoneViewer: View {
    @ObservedObject var share: ScreenShare
    let image: NSImage

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { area in
                let frame = ScreenLayout.image(image.size, in: area.size)
                Image(nsImage: image).resizable()
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .frame(width: area.size.width, height: area.size.height)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { drag in if start == nil { start = drag.time } }
                        .onEnded { drag in
                            if let payload = ScreenLayout.gesture(from: drag.startLocation, to: drag.location,
                                                                 in: frame, seconds: drag.time.timeIntervalSince(start ?? drag.time)) {
                                share.sendGesture(payload)
                            }
                            start = nil
                        },
                             including: share.canTouch ? .all : .none)
            }
            .background(Color.black)
            HStack(spacing: 8) {
                if share.touchPaused {
                    Text(L10n.text("ui.mac_phone_paused", fallback: "Open an app on your phone"))
                        .font(.callout).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                } else if share.canTouch {
                    Label(L10n.text("ui.mac_phone_control", fallback: "Click or drag"), systemImage: "hand.tap.fill")
                        .foregroundStyle(.green).lineLimit(1)
                }
                if !share.touchPaused {
                    Text((share.hevc ? "H.265" : "JPEG") + (share.fps.map { " · \($0) FPS" } ?? ""))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                StopSharingButton(stop: share.stop)
            }.padding(10)
        }
    }

    @State private var start: Date?
}

@MainActor
final class SharePanel: NSPanel, NSWindowDelegate {
    var onClose: (() -> Void)?

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        onClose?()
        return false
    }
}
