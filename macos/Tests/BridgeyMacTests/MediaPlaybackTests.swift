import XCTest
@testable import BridgeyMac

final class MediaPlaybackTests: XCTestCase {
    private let current = MediaSnapshot(title: "Track", artist: "Artist", playing: true,
                                        position: 13, duration: 180, volume: 70)
    private func sample(_ fields: [String], attempt: Int = 0) -> PlaybackRead {
        PlaybackRead(output: fields.joined(separator: "\u{1f}"), previous: current, attempt: attempt)
    }

    func testReadFailureDoesNotPublishAnEmptyPanelOrClaimAccessWasDenied() {
        for output in [nil, "", "invalid", "t\u{1f}a\u{1f}playing\u{1f}4\u{1f}20\u{1f}unknown"] {
            for attempt in 0..<3 {
                let read = PlaybackRead(output: output, previous: current, attempt: attempt)
                XCTAssertNil(read.snapshot)
                XCTAssertNotNil(read.retryAfter)
            }
            let last = PlaybackRead(output: output, previous: current, attempt: 3)
            XCTAssertNil(last.retryAfter)
            XCTAssertEqual(last.snapshot?.detail, "Refresh the selected player on your Mac")
        }
    }

    func testExplicitAutomationDenialSurfacesImmediately() {
        let read = PlaybackRead(output: PlaybackRead.denied, previous: current, attempt: 0)
        XCTAssertNil(read.retryAfter)
        XCTAssertEqual(read.snapshot?.detail, "Allow Bridgey in System Settings → Privacy & Security → Automation")
        XCTAssertTrue(read.snapshot?.title.isEmpty == true)
    }

    func testSeekCanTemporarilyLoseTrackOrDuration() {
        let empty = ["", "", "stopped", "0", "0", "38"]
        XCTAssertNil(sample(empty).snapshot)
        XCTAssertNotNil(sample(empty).retryAfter)
        XCTAssertNil(sample(["Track", "Artist", "playing", "0", "0", "38"]).snapshot)
        let recovered = sample(["Track", "Artist", "playing", "93", "180", "38"], attempt: 1)
        XCTAssertNil(recovered.retryAfter)
        XCTAssertEqual(recovered.snapshot?.detail, "")
        XCTAssertEqual(recovered.snapshot?.position, 93)
        XCTAssertEqual(recovered.snapshot?.volume, 38)
        XCTAssertTrue(recovered.snapshot?.sameTrack(as: current) == true)
        XCTAssertEqual(sample(empty, attempt: 3).snapshot?.title, "")
        XCTAssertNil(sample(empty, attempt: 3).retryAfter)
    }

    func testLaunchPublishesControlsBeforeMetadataAndDoesNotPollAnIdlePlayer() {
        let output = ["", "", "stopped", "0", "0", "25"].joined(separator: "\u{1f}")
        let open = MediaSnapshot(detail: "Open Spotify on your Mac")
        let first = PlaybackRead(output: output, previous: open, attempt: 0)
        XCTAssertEqual(first.snapshot?.detail, "")
        XCTAssertNotNil(first.retryAfter)
        let idle = MediaSnapshot(volume: 25)
        XCTAssertNil(PlaybackRead(output: output, previous: idle, attempt: 0).retryAfter)
        XCTAssertNil(PlaybackRead(output: output, previous: idle, attempt: 3).retryAfter)
    }

    func testTrackChangeDoesNotReuseArtworkOrSuppressAValidPausedState() {
        let read = sample(["Next", "Artist", "paused", "-1", "250", "101"])
        XCTAssertTrue(read.snapshot?.sameTrack(as: current) == false)
        XCTAssertEqual(read.snapshot?.playing, false)
        XCTAssertEqual(read.snapshot?.volume, 100)
        XCTAssertEqual(read.snapshot?.position, 0)
        XCTAssertNil(read.retryAfter)
    }

    func testPlaybackHintsAndReadOnlyScriptsAreScopedToSupportedPlayers() {
        for player in [MediaPlayer.off, .yandexMusic] {
            XCTAssertNil(player.playbackNotification)
            XCTAssertNil(player.playbackScript)
        }
        XCTAssertNotEqual(MediaPlayer.music.playbackNotification, MediaPlayer.spotify.playbackNotification)
        for player in [MediaPlayer.music, .spotify] {
            let source = player.playbackScript ?? ""
            XCTAssertTrue(source.contains(player.bundleID ?? "missing"))
            XCTAssertTrue(source.contains("-1743"))
            XCTAssertFalse(source.contains("set player position"))
            XCTAssertFalse(source.contains("set sound volume"))
            XCTAssertEqual(source.contains("/ 1000"), player == .spotify)
        }
    }
}
