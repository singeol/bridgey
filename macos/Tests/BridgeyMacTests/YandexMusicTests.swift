import XCTest
@testable import BridgeyMac

final class YandexMusicTests: XCTestCase {
    private final class Node: YandexElement {
        let role: String
        var label: String
        var children: [Node]
        var enabled = true
        var presses = 0
        var accepts = true
        init(_ role: String, _ label: String = "", _ children: [Node] = []) {
            self.role = role
            self.label = label
            self.children = children
        }
        func press() -> Bool { presses += 1; return accepts }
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
        XCTAssertEqual(state.title, "")
        XCTAssertEqual(state.artist, "")
        XCTAssertFalse(state.playing)
        XCTAssertEqual(state.controls, ["toggle", "next"])
        XCTAssertEqual(state.payload(player: .yandexMusic)["player"] as? String, "Yandex Music")
        XCTAssertNil(state.payload(player: .yandexMusic)["volumeStep"])
        XCTAssertNil(state.payload(player: .spotify)["volumeStep"])
        XCTAssertEqual(state.payload(player: .yandexMusic)["controls"] as? [String], state.controls)
        XCTAssertFalse(panel.perform(.pause))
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

    func testToggleIgnoresPlayPauseLabelChangesButRejectsOtherButtons() throws {
        let toggle = Node("AXButton", "Пауза")
        let previous = Node("AXButton", "Предыдущая песня")
        let panel = try XCTUnwrap(YandexPanel(window: window([previous, toggle], name: "Плеер")))
        XCTAssertTrue(panel.perform(.previous))
        for label in ["Пауза", "Воспроизведение", "Playback", "Pause"] {
            toggle.label = label
            XCTAssertEqual(panel.snapshot.controls, ["toggle", "previous"])
            XCTAssertFalse(panel.snapshot.playing)
            XCTAssertFalse(panel.perform(.pause))
            XCTAssertTrue(panel.perform(.toggle))
        }
        toggle.label = "Like"
        XCTAssertFalse(panel.perform(.toggle))
        XCTAssertEqual(toggle.presses, 4)
        XCTAssertEqual(previous.presses, 1)
    }

    func testNoSlidersMetadataOrAutomaticPauseForYandex() throws {
        let time = Node("AXSlider", "Manage time code")
        let volume = Node("AXSlider", "Manage volume")
        let toggle = Node("AXButton", "Pause")
        let next = Node("AXButton", "Next song")
        let panel = try XCTUnwrap(YandexPanel(window: window([
            toggle, next, time, volume, Node("AXStaticText", "Artist — Stale track")
        ])))
        let state = panel.snapshot
        XCTAssertEqual(state.controls, ["toggle", "next"])
        XCTAssertEqual(state.title, "")
        XCTAssertEqual(state.artist, "")
        XCTAssertNil(state.artwork)
        XCTAssertEqual(state.duration, 0)
        XCTAssertEqual(state.position, 0)
        XCTAssertEqual(state.volume, 0)
        XCTAssertFalse(panel.perform(.play))
        XCTAssertFalse(panel.perform(.seek(10)))
        XCTAssertFalse(panel.perform(.volume(50)))
        XCTAssertFalse(panel.perform(.pause))
        XCTAssertEqual([toggle, next, time, volume].map { $0.presses }, [0, 0, 0, 0])
        XCTAssertFalse(MediaPlayer.yandexMusic.supportsCallPause)
        XCTAssertFalse(MediaPlayer.off.supportsCallPause)
        XCTAssertTrue(MediaPlayer.music.supportsCallPause)
        XCTAssertTrue(MediaPlayer.spotify.supportsCallPause)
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
