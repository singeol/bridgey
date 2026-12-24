import XCTest
@testable import BridgeyMac

final class YandexMusicTests: XCTestCase {
    private final class Node: YandexElement {
        let role: String
        var label: String
        var children: [Node]
        var enabled = true
        var slider: YandexSlider?
        var presses = 0
        var written: Double?
        var accepts = true
        init(_ role: String, _ label: String = "", _ children: [Node] = []) {
            self.role = role
            self.label = label
            self.children = children
        }
        func press() -> Bool { presses += 1; return accepts }
        var ignoreWrite = false
        func setValue(_ value: Double) -> Bool {
            written = value
            if accepts, !ignoreWrite, let slider {
                self.slider = YandexSlider(value: value, maximum: slider.maximum, writable: slider.writable)
            }
            return accepts
        }
    }

    private func window(_ controls: [Node], name: String = "Player") -> Node {
        Node("AXWindow", "", [Node("AXWebArea", "", [Node("AXGroup", name, controls)])])
    }

    func testPermissionTargetsOnlyYandexMusicWhenSupported() {
        let scoped = YandexMusicAccess.selectedApps
        for prompt in [false, true] {
            let options = scoped.options(prompt: prompt)
            XCTAssertEqual(options["AXTrustedCheckOptionTargetBundleIdentifier"] as? String, "ru.yandex.desktop.music")
            XCTAssertEqual(options["AXTrustedCheckOptionPrompt"] as? Bool, prompt ? true : nil)
        }
        XCTAssertTrue(scoped.instructions.contains("Choose Apps"))
        XCTAssertTrue(scoped.instructions.contains("System & App Protection Override"))
    }

    func testOlderMacPermissionPathsNeverPromptDuringRefresh() {
        for access in [YandexMusicAccess.accessibility, .protectionOverride] {
            XCTAssertTrue(access.options(prompt: false).isEmpty)
            XCTAssertEqual(access.options(prompt: true).count, 1)
            XCTAssertEqual(access.options(prompt: true)["AXTrustedCheckOptionPrompt"] as? Bool, true)
        }
        XCTAssertTrue(YandexMusicAccess.accessibility.instructions.contains("Accessibility"))
        XCTAssertTrue(YandexMusicAccess.protectionOverride.instructions.contains("System & App Protection Override"))
    }

    func testOnlyPlayerControlsCanBePressed() throws {
        let recommendation = Node("AXButton", "Playback")
        let play = Node("AXButton", "Playback")
        let next = Node("AXButton", "Next song")
        let back = Node("AXButton", "Previous song")
        back.enabled = false
        let root = window([Node("AXGroup", "", [Node("AXStaticText", "Artist — Track")]), back, play, next])
        root.children.append(Node("AXGroup", "My Vibe", [recommendation]))
        let panel = try XCTUnwrap(YandexPanel(window: root))
        let state = panel.snapshot
        XCTAssertEqual(state.title, "Track")
        XCTAssertEqual(state.artist, "Artist")
        XCTAssertFalse(state.playing)
        XCTAssertEqual(state.controls, ["toggle", "next"])
        XCTAssertEqual(state.payload(player: .yandexMusic)["player"] as? String, "Yandex Music")
        XCTAssertEqual(state.payload(player: .yandexMusic)["volumeStep"] as? Int, 5)
        XCTAssertNil(state.payload(player: .spotify)["volumeStep"])
        XCTAssertEqual(state.payload(player: .yandexMusic)["controls"] as? [String], state.controls)
        XCTAssertTrue(panel.perform(.pause))
        XCTAssertEqual(play.presses, 0)
        XCTAssertTrue(panel.perform(.toggle))
        XCTAssertTrue(panel.perform(.next))
        XCTAssertFalse(panel.perform(.previous))
        XCTAssertEqual(play.presses, 1)
        XCTAssertEqual(next.presses, 1)
        XCTAssertEqual(back.presses, 0)
        XCTAssertEqual(recommendation.presses, 0)
        next.accepts = false
        XCTAssertFalse(panel.perform(.next))
    }

    func testCallPauseNeverResumesAfterLabelChanges() throws {
        let pause = Node("AXButton", "Пауза")
        let previous = Node("AXButton", "Предыдущая песня")
        let panel = try XCTUnwrap(YandexPanel(window: window([previous, pause], name: "Плеер")))
        XCTAssertTrue(panel.snapshot.playing)
        XCTAssertTrue(panel.perform(.previous))
        XCTAssertTrue(panel.perform(.pause))
        pause.label = "Воспроизведение"
        XCTAssertFalse(panel.perform(.pause))
        XCTAssertEqual(pause.presses, 1)
    }

    func testSlidersRespectNativeRangesAndWritability() throws {
        let time = Node("AXSlider", "Управление таймкодом")
        let volume = Node("AXSlider", "Управление громкостью")
        time.slider = YandexSlider(value: 35, maximum: 163, writable: true)
        volume.slider = YandexSlider(value: 0.75, maximum: 1, writable: true)
        let panel = try XCTUnwrap(YandexPanel(window: window([Node("AXButton", "Пауза"), time, volume], name: "Плеер")))
        XCTAssertEqual(panel.snapshot.position, 35)
        XCTAssertEqual(panel.snapshot.duration, 163)
        XCTAssertEqual(panel.snapshot.volume, 75)
        XCTAssertEqual(panel.snapshot.controls, ["toggle", "seek", "volume"])
        XCTAssertFalse(panel.perform(.seek(164)))
        XCTAssertFalse(panel.perform(.volume(-1)))
        XCTAssertNil(time.written)
        XCTAssertNil(volume.written)
        XCTAssertTrue(panel.perform(.seek(10), settle: {}))
        XCTAssertEqual(time.written, 10)
        XCTAssertTrue(panel.perform(.volume(25), send: { key, count in
            XCTAssertEqual(key, .quieter)
            let current = volume.slider?.value ?? 0
            volume.slider = YandexSlider(value: current - Double(count) * 0.05, maximum: 1, writable: true)
            return true
        }, settle: {}))
        XCTAssertNil(volume.written)
        XCTAssertEqual(panel.snapshot.volume, 25)
        volume.slider = YandexSlider(value: 75, maximum: 100, writable: false)
        XCTAssertEqual(panel.snapshot.controls, ["toggle", "seek", "volume"])
        volume.enabled = false
        XCTAssertEqual(panel.snapshot.controls, ["toggle", "seek"])
        XCTAssertFalse(panel.perform(.volume(20)))
        XCTAssertNil(YandexSlider(value: .nan, maximum: 1, writable: true))
        XCTAssertNil(YandexSlider(value: 0, maximum: .infinity, writable: false))
    }

    func testTimecodeFallsBackAfterAnIgnoredWrite() throws {
        let time = Node("AXSlider", "Manage time code")
        time.slider = YandexSlider(value: 35, maximum: 200, writable: true)
        time.ignoreWrite = true
        let panel = try XCTUnwrap(YandexPanel(window: window([Node("AXButton", "Pause"), time])))
        var batches = [Int]()
        XCTAssertTrue(panel.perform(.seek(155), send: { key, count in
            XCTAssertEqual(key, .forward)
            batches.append(count)
            time.slider = YandexSlider(value: (time.slider?.value ?? 0) + Double(count * 2), maximum: 200, writable: true)
            return true
        }, settle: {}))
        XCTAssertEqual(batches.first, 1)
        XCTAssertTrue(batches.allSatisfy { $0 <= 16 })
        XCTAssertEqual(panel.snapshot.position, 155)
        XCTAssertTrue(panel.perform(.seek(115), send: { key, count in
            XCTAssertEqual(key, .backward)
            time.slider = YandexSlider(value: (time.slider?.value ?? 0) - Double(count * 2), maximum: 200, writable: true)
            return true
        }, settle: {}))
        XCTAssertEqual(panel.snapshot.position, 115)
    }

    func testIgnoredOrRevokedControlsStopAfterOneProbe() throws {
        let volume = Node("AXSlider", "Manage volume")
        volume.slider = YandexSlider(value: 0.75, maximum: 1, writable: false)
        let panel = try XCTUnwrap(YandexPanel(window: window([
            Node("AXButton", "Playback"), Node("AXButton", "Next song"), volume
        ])))
        var calls = 0
        XCTAssertFalse(panel.perform(.volume(100), send: { step, count in
            XCTAssertEqual(step, .louder)
            calls += count
            return true
        }, settle: {}))
        XCTAssertEqual(calls, 1)
        XCTAssertFalse(panel.perform(.volume(0), valid: { false }, send: { _, count in
            calls += count
            return true
        }, settle: {}))
        XCTAssertEqual(calls, 1)
        XCTAssertNil(volume.written)
    }

    func testMissingOrAmbiguousPanelIsRejected() {
        let play = Node("AXButton", "Playback")
        let next = Node("AXButton", "Next song")
        XCTAssertNil(YandexPanel(window: window([play, next], name: "Recommended")))
        XCTAssertNil(YandexPanel(window: window([play, next, Node("AXButton", "Pause")])))
        XCTAssertNil(YandexPanel(window: window([play, next, next])))
        XCTAssertNil(YandexPanel(window: window([play])))
        XCTAssertNil(YandexPanel(window: window([play, next]), deadline: 0))
        XCTAssertNil(YandexPanel(window: window([play, next] + Array(repeating: Node("AXGroup"), count: 129))))
        XCTAssertEqual(MediaPlayer.yandexMusic.bundleID, "ru.yandex.desktop.music")
        XCTAssertNil(MediaPlayer.off.bundleID)
        XCTAssertNil(MediaSnapshot().payload(player: .music)["controls"])
    }
}
