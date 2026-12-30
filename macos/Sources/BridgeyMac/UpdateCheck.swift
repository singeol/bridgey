import Foundation
import SwiftUI

enum ReleaseVersion {
    static func newer(tag: String, installed: String) throws -> Bool {
        func parts(_ value: String) throws -> [Int] {
            guard value.range(of: #"^(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\.(0|[1-9][0-9]{0,8})\z"#,
                              options: .regularExpression) != nil else { throw URLError(.cannotParseResponse) }
            return value.split(separator: ".").compactMap { Int($0) }
        }
        guard tag.first == "v" else { throw URLError(.cannotParseResponse) }
        let latest = try parts(String(tag.dropFirst()))
        let base = try parts(String(installed.prefix { $0 != "-" }))
        return base.lexicographicallyPrecedes(latest) || (base == latest && installed.contains("-"))
    }

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func check(installed: String) async throws -> Bool {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 15
        let session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/singeol/bridgey/releases/latest")!)
        request.setValue("Bridgey", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await session.bytes(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 262_144 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard !release.draft, !release.prerelease else { throw URLError(.cannotParseResponse) }
        return try newer(tag: release.tag_name, installed: installed)
    }
}

struct UpdateCheck: View {
    private enum Status { case idle, checking, current, available, failed }
    let installed: String
    @State private var status = Status.idle

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(status == .checking ? L10n.text("ui.update_checking", fallback: "Checking…")
                   : L10n.text("ui.update_check", fallback: "Check for updates")) {
                status = .checking
            }
            .disabled(status == .checking)
            .task(id: status) {
                guard status == .checking else { return }
                do {
                    let available = try await ReleaseVersion.check(installed: installed)
                    if !Task.isCancelled { status = available ? .available : .current }
                } catch {
                    if !Task.isCancelled { status = .failed }
                }
            }
            .onDisappear { if status == .checking { status = .idle } }
            Text(L10n.text("ui.update_github_hint", fallback: "Checks GitHub for a stable release only when you click."))
                .font(.caption).foregroundStyle(.secondary)
            switch status {
            case .available: Text(L10n.text("ui.update_available", fallback: "An update is available."))
            case .current: Text(L10n.text("ui.update_current", fallback: "No newer version available."))
            case .failed: Text(L10n.text("ui.update_failed", fallback: "Could not check for updates. Try again."))
            default: EmptyView()
            }
            if status == .available || status == .failed {
                Link("GitHub ↗", destination: URL(string: "https://github.com/singeol/bridgey/releases/latest")!)
            }
        }
    }
}
