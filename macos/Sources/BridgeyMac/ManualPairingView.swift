import SwiftUI

struct ManualPairingView: View {
    let connect: (PairingEndpoint) -> Void
    @State private var expanded = false
    @State private var address = ""
    @State private var router: String?
    @State private var showError = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("pair.instructions", fallback: "In Bridgey on Android, tap Show phone IP and enter the address here."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    TextField(L10n.text("pair.address", fallback: "Phone IP address"), text: $address)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(submit)
                        .onChange(of: address) { _ in showError = false }
                    Button(L10n.text("pair.connect", fallback: "Connect"), action: submit)
                        .buttonStyle(.borderedProminent)
                        .disabled(address.isEmpty)
                }
                if showError {
                    Text(L10n.text("pair.invalid", fallback: "Enter a private IPv4 address, such as 192.168.43.1."))
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let router {
                    Button {
                        address = router
                    } label: {
                        Text(String(format: L10n.text("pair.router", fallback: "Using your phone’s hotspot? Fill in %@"), router))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }
            .padding(.top, 5)
            .task {
                router = await Task.detached(priority: .userInitiated) { WiFiHotspot.routerAddress() }.value
            }
        } label: {
            Label(L10n.text("pair.manual", fallback: "Pair by IP address"), systemImage: "network")
        }
    }

    private func submit() {
        guard let endpoint = PairingEndpoint(phoneAddress: address) else {
            showError = true
            return
        }
        connect(endpoint)
    }
}
