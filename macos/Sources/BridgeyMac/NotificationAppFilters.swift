import AppKit
import ImageIO
import SwiftUI

enum SettingsDestination: Hashable {
    case main, notifications, devices

    var title: String {
        switch self {
        case .main: L10n.text("ui.settings", fallback: "Settings")
        case .notifications: L10n.text("ui.notifApps", fallback: "App notifications")
        case .devices: L10n.text("ui.paired", fallback: "Paired devices")
        }
    }
}

struct NotificationApp: Identifiable {
    let id: String
    let name: String
    let icon: Data?

    func matches(_ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty || name.localizedCaseInsensitiveContains(term) || id.localizedCaseInsensitiveContains(term)
    }

    var thumbnail: NSImage? {
        guard let icon, let source = CGImageSourceCreateWithData(icon as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, (1...512).contains(w),
              let h = props[kCGImagePropertyPixelHeight] as? Int, (1...512).contains(h),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: 32, height: 32))
    }
}

// Only apps that have forwarded a notification appear here. Persist explicit
// mute choices, never an inventory, notification text or icons.
@MainActor
final class NotificationAppFilters: ObservableObject {
    private static let key = "settings.notificationApps.muted"
    private let defaults: UserDefaults
    @Published private var muted: [String: String]
    @Published private var seen: [String: NotificationApp] = [:]
    private var order: [String] = []

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        muted = defaults.dictionary(forKey: Self.key) as? [String: String] ?? [:]
    }

    func apps(matching query: String) -> [NotificationApp] {
        var all = seen
        for (id, name) in muted where all[id] == nil {
            all[id] = NotificationApp(id: id, name: name, icon: nil)
        }
        return all.values.filter { $0.matches(query) }.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
        }
    }

    func isEnabled(_ id: String) -> Bool { muted[id] == nil }

    func setEnabled(_ enabled: Bool, for app: NotificationApp) {
        if enabled { muted.removeValue(forKey: app.id) }
        else { muted[app.id] = app.name }
        defaults.set(muted, forKey: Self.key)
    }

    func accepts(package id: String, name: String, icon: String?) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 256, id.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        let label = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(128))
        let image = remoteNotificationIconData(icon) ?? seen[id]?.icon
        order.removeAll { $0 == id }
        order.append(id)
        if order.count > 512 { seen.removeValue(forKey: order.removeFirst()) }
        if seen[id]?.name != label || seen[id]?.icon != image {
            seen[id] = NotificationApp(id: id, name: label.isEmpty ? id : label, icon: image)
        }
        return isEnabled(id)
    }
}

struct NotificationAppList: View {
    @ObservedObject var filters: NotificationAppFilters
    let query: String

    var body: some View {
        let apps = filters.apps(matching: query)
        Section {
            Text(L10n.text("ui.notifHelp", fallback: "Turn off alerts and history for individual apps on this Mac."))
                .font(.caption).foregroundStyle(.secondary)
            if apps.isEmpty {
                Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                     ? L10n.text("ui.notifEmpty", fallback: "No apps have sent notifications yet.")
                     : L10n.text("ui.search_empty", fallback: "No matching apps"))
                    .foregroundStyle(.secondary)
            }
            ForEach(apps) { app in
                Toggle(isOn: Binding(
                    get: { filters.isEnabled(app.id) },
                    set: { filters.setEnabled($0, for: app) }
                )) {
                    HStack(spacing: 10) {
                        if let icon = app.thumbnail {
                            Image(nsImage: icon).resizable().scaledToFit().frame(width: 32, height: 32)
                        } else {
                            Image(systemName: "app.dashed").font(.title2).foregroundStyle(.secondary)
                                .frame(width: 32, height: 32)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: app.name).lineLimit(1)
                            Text(verbatim: app.id).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .toggleStyle(.switch)
            }
        }
    }
}
