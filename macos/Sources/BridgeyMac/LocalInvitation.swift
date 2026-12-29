import CoreImage.CIFilterBuiltins
import Darwin
import SwiftUI

struct LocalInvitation: Equatable {
    let token: String
    let addresses: [String]
    private let expires: TimeInterval

    init?(addresses: [String], now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard !addresses.isEmpty else { return nil }
        token = UUID().uuidString.lowercased()
        self.addresses = Array(addresses.prefix(4))
        expires = now + 90
    }

    // Keep the invitation in the fragment so an HTTP request for the
    // fallback page contains neither the token nor the Mac's addresses.
    var content: String { "https://bridgey.ai/pair/#1:\(token):" + addresses.joined(separator: ",") }

    func accepts(_ value: String, on current: [String], now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        now < expires && value == "qr:" + token && addresses == Array(current.prefix(4))
    }

    // While the code is visible, a background LAN offer must not take its place.
    static func allowsOffer(_ id: String?, invitation: LocalInvitation?, addresses: () -> [String] = localAddresses) -> Bool {
        guard let invitation else { return id?.hasPrefix("qr:") != true }
        guard let id else { return false }
        return invitation.accepts(id, on: addresses())
    }

    static func localAddresses() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return [] }
        defer { freeifaddrs(head) }
        var result = Set<String>()
        for item in sequence(first: head, next: { $0.pointee.ifa_next }) {
            let entry = item.pointee
            guard let addr = entry.ifa_addr, Int32(addr.pointee.sa_family) == AF_INET,
                  entry.ifa_flags & UInt32(IFF_UP) != 0,
                  entry.ifa_flags & UInt32(IFF_LOOPBACK | IFF_POINTOPOINT) == 0 else { continue }
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("en") || name == "bridge100" else { continue }
            var buffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buffer, socklen_t(buffer.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let host = String(cString: buffer)
            let octets = host.split(separator: ".").compactMap { Int($0) }
            guard octets.count == 4 else { continue }
            if octets[0] == 10 || octets[0] == 192 && octets[1] == 168 ||
                octets[0] == 172 && (16...31).contains(octets[1]) { result.insert(host) }
        }
        return result.sorted()
    }

    var image: CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(content.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        return CIContext().createCGImage(output, from: output.extent)
    }
}

struct InvitationPanel: View {
    @ObservedObject var pairing: PairingCoordinator
    @State private var unavailable = false

    var body: some View {
        VStack(spacing: 8) {
            if let invitation = pairing.invitation, let image = invitation.image {
                Image(decorative: image, scale: 1)
                    .interpolation(.none).resizable().frame(width: 196, height: 196)
                    .padding(20).background(.white, in: RoundedRectangle(cornerRadius: 10))
                Text(L10n.text("ui.scan_help", fallback: "Scan with your phone’s camera or Bridgey within 90 seconds."))
                    .font(.caption).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Button(L10n.text("ui.qr_close", fallback: "Close code")) { pairing.closeInvitation() }
            } else {
                Button {
                    pairing.showInvitation()
                    unavailable = pairing.invitation == nil
                } label: {
                    Label(L10n.text("ui.show_qr", fallback: "Show QR code"), systemImage: "qrcode")
                }
                if unavailable {
                    Text(L10n.text("ui.qr_unavailable", fallback: "Connect to Wi-Fi or the phone’s hotspot and try again."))
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .onDisappear { pairing.closeInvitation() }
    }
}
