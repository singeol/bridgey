import XCTest
@testable import BridgeyMac

final class BridgeySettingsTests: XCTestCase {
    func testGlobalSwitchOverridesDeviceSetting() {
        XCTAssertFalse(effectiveFeatureEnabled(globalEnabled: false, deviceEnabled: true))
        XCTAssertFalse(effectiveFeatureEnabled(globalEnabled: false, deviceEnabled: nil))
    }

    func testDeviceSwitchOverridesEnabledGlobalDefault() {
        XCTAssertFalse(effectiveFeatureEnabled(globalEnabled: true, deviceEnabled: false))
        XCTAssertTrue(effectiveFeatureEnabled(globalEnabled: true, deviceEnabled: true))
        XCTAssertTrue(effectiveFeatureEnabled(globalEnabled: true, deviceEnabled: nil))
    }

    func testFeatureRequiresBothDevicesToOfferIt() {
        XCTAssertTrue(effectiveFeatureAvailable(localEnabled: true, remoteEnabled: true))
        XCTAssertFalse(effectiveFeatureAvailable(localEnabled: true, remoteEnabled: false))
        XCTAssertFalse(effectiveFeatureAvailable(localEnabled: false, remoteEnabled: true))
    }


    func testBluetoothWaitsForPeerAndKeepsRelaySeparate() {
        XCTAssertEqual(BluetoothListener.features, Set(BridgeyFeature.allCases))
        XCTAssertFalse(defaultRemoteFeatureState(bluetooth: true).values.contains(true))
        XCTAssertEqual(defaultRemoteFeatureState()[.findDevice], true)
        let commands: Set<String> = [
            "find.start", "find.stop", "find.started", "find.stopped",
            "notifications.post", "notifications.remove", "notifications.dismiss", "notifications.action",
            "calls.request", "calls.started", "calls.confirmation_required", "calls.rejected",
            "quick.request", "quick.result"
        ]
        XCTAssertTrue(commands.isSubset(of: BluetoothListener.kinds))
        XCTAssertTrue(commands.isDisjoint(with: RelayConfiguration.kinds))
        XCTAssertFalse(BluetoothListener.kinds.contains { $0.hasPrefix("relay.") })
    }

    func testBluetoothBuild51AndRevocation() throws {
        let old: Set<BridgeyFeature> = [.battery, .clipboard, .ping, .media, .files]
        var values = Dictionary(uniqueKeysWithValues: BridgeyFeature.allCases.map { ($0.rawValue, old.contains($0)) })
        func received() throws -> [BridgeyFeature: Bool] {
            try XCTUnwrap(FeatureStatePayload(name: "Test", version: 1, features: values).peerFeatures)
        }
        XCTAssertEqual(Set(try received().filter { $0.value }.keys), old)
        for feature in BluetoothListener.features.subtracting(old) {
            values[feature.rawValue] = true
            let granted = try XCTUnwrap(received()[feature])
            XCTAssertTrue(effectiveFeatureAvailable(localEnabled: true, remoteEnabled: granted))
            XCTAssertFalse(effectiveFeatureAvailable(localEnabled: false, remoteEnabled: granted))
            values[feature.rawValue] = false
            XCTAssertEqual(try received()[feature], false)
        }
        values["links"] = nil
        XCTAssertEqual(try received()[.links], false)
        values["notifications"] = nil
        XCTAssertNil(FeatureStatePayload(name: "Test", version: 1, features: values).peerFeatures)
    }

    func testLiveCallsRequireExplicitConsentAndBothFeatures() {
        var flags = Dictionary(uniqueKeysWithValues: BridgeyFeature.allCases.map { ($0.rawValue, true) })
        func allowed() -> Bool { FeatureStatePayload(name: "Test", version: 1, features: flags).sharesCallStatus }
        XCTAssertFalse(allowed())
        flags["call_status"] = true
        for key in ["notifications", "calls", "call_status"] {
            XCTAssertTrue(allowed())
            flags[key] = false
            XCTAssertFalse(allowed())
            flags[key] = true
        }
        XCTAssertFalse(FeatureStatePayload(name: "Test", version: 2, features: flags).sharesCallStatus)
    }

    func testNewerFeaturesAreOffForLegacyPeers() {
        XCTAssertFalse(featureEnabledByLegacyPeer(.calls))
        XCTAssertFalse(featureEnabledByLegacyPeer(.ping))
        XCTAssertTrue(featureEnabledByLegacyPeer(.battery))
    }
}
