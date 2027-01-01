import XCTest
@testable import BridgeyMac

final class NotificationAppFilterTests: XCTestCase {
    @MainActor func testFilterIsPerPackageAndOnlyMutedChoicesPersist() throws {
        let suite = "dev.bridgey.filter.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let filter = NotificationAppFilters(defaults: defaults)
        XCTAssertTrue(filter.accepts(package: "dev.first", name: "Почта", icon: nil))
        XCTAssertTrue(filter.accepts(package: "dev.next", name: "Почта", icon: nil))
        XCTAssertEqual(filter.apps(matching: " ПОЧ ").map(\.id), ["dev.first", "dev.next"])
        let first = try XCTUnwrap(filter.apps(matching: "FIRST").first)
        filter.setEnabled(false, for: first)
        XCTAssertFalse(filter.accepts(package: "dev.first", name: "Renamed", icon: nil))
        XCTAssertTrue(filter.accepts(package: "dev.next", name: "Почта", icon: nil))
        let restored = NotificationAppFilters(defaults: defaults)
        XCTAssertEqual(restored.apps(matching: "").map(\.id), ["dev.first"])
        XCTAssertFalse(restored.isEnabled(first.id))
        restored.setEnabled(true, for: first)
        XCTAssertTrue(NotificationAppFilters(defaults: defaults).isEnabled(first.id))
        XCTAssertFalse(restored.accepts(package: "broken\nkey", name: "bad", icon: nil))
    }

    func testLanguageChoicesAndFileNames() {
        XCTAssertEqual(Set(L10n.languages.map { $0.0 }), ["en", "ru", "de", "es", "fr", "pt-BR", "hi"])
        XCTAssertEqual(L10n.supported("fr"), "fr")
        XCTAssertEqual(L10n.supported("unknown"), "")
        XCTAssertEqual(L10n.supported(nil), "")
        let name = "Письмо %@ 100% to Me.txt"
        XCTAssertTrue(L10n.transferStatus("Sending \(name)…", name: name).contains(name))
        XCTAssertTrue(L10n.transferStatus("Saved \(name) to /tmp/test", name: name).contains("/tmp/test"))
    }
}
