package dev.bridgey.android

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.*
import org.junit.Test

class QuickActionsTest {
    @Test fun playbackAdvancesBetweenSamplesAndStopsOnPause() {
        val a = MacMediaState(player = "Music", title = "Example", playing = true, position = 20,
            duration = 150, sampleMs = 1000)
        assertEquals(22_500L, a.positionMs(3500))
        val stale = a.copy(volume = 30).sampledAfter(a, 11000)
        assertEquals(30_000L, stale.positionMs(11000))
        val sought = stale.copy(position = 8).sampledAfter(stale, 12000)
        assertEquals(9_000L, sought.positionMs(13000))
        assertEquals(150_000L, sought.positionMs(200000))
        val paused = sought.copy(playing = false).sampledAfter(sought, 14000)
        assertEquals(8_000L, paused.positionMs(99000))
        assertEquals(8_000L, sought.copy(title = "Different").sampledAfter(sought, 19000).positionMs(19000))
    }

    @Test fun mediaSessionRejectsStaleOrUnavailableControls() {
        val a = MacMediaState(player = "Spotify", detail = "", duration = 100,
            controls = setOf("toggle", "next", "seek"))
        assertEquals("toggle", a.transportCommand("play"))
        assertEquals("pause", a.copy(playing = true).transportCommand("pause"))
        assertNull(a.copy(playing = true).transportCommand("play"))
        assertNull(a.transportCommand("pause"))
        assertNull(a.transportCommand("previous"))
        assertNull(a.transportCommand("volume"))
        assertNull(a.copy(detail = "Disconnected").transportCommand("next"))
        assertNull(a.copy(duration = 0).transportCommand("seek"))
        assertEquals("seek", a.transportCommand("seek"))
        assertNull(a.transportCommand("unknown"))
    }

    @Test fun explicitPlaybackMatchesTheIconAndCannotCrossPlayers() {
        for (player in listOf("Music", "Spotify")) {
            val state = MacMediaState(player = player, title = "A", duration = 60, detail = "", explicitPlayback = true,
                controls = enabledMediaControls(player, "", null))
            val playing = state.copy(playing = true)
            assertEquals("play", state.commandFrom(state, state.playbackAction))
            assertEquals("pause", playing.commandFrom(playing, playing.playbackAction))
            assertNull(playing.commandFrom(state, state.playbackAction))
            assertNull(state.commandFrom(playing, playing.playbackAction))
            assertNull(state.commandFrom(state.copy(player = "Yandex Music"), "next"))
            assertNull(state.commandFrom(state.copy(title = "B"), "seek"))
            assertEquals("toggle", state.copy(explicitPlayback = false).transportCommand("play"))
        }
        val simple = MacMediaState(player = "Yandex Music", detail = "", controls = setOf("toggle"))
        assertEquals("toggle", simple.commandFrom(simple, simple.playbackAction))
        assertNull(decodeMediaCover(null))
        assertNull(decodeMediaCover("a".repeat(21849)))
    }

    @Test fun yandexMusicDropsUnreliableDataEvenFromOlderMacs() {
        val old = listOf("previous", "toggle", "next", "seek", "volume")
        val allowed = setOf("previous", "toggle", "next")
        assertEquals(allowed, enabledMediaControls("Yandex Music", "", old))
        for (playing in listOf(true, false)) {
            val stale = MacMediaState(player = "Yandex Music", detail = "", title = "Stale", artist = "Stale",
                position = 70, duration = 215, volume = 75, artwork = "stale", playing = playing, controls = old.toSet())
            val state = stale.sampledAfter(MacMediaState(), 5000)
            assertEquals(MacMediaState(player = "Yandex Music", detail = "", controls = allowed), state)
            assertTrue(state.buttonsOnly)
            assertTrue(state.hasTransport)
            for (button in allowed) assertEquals(button, state.transportCommand(button))
            for (action in listOf("pause", "play", "seek", "volume", "unknown")) {
                assertNull(stale.transportCommand(action))
                assertNull(state.transportCommand(action))
            }
            assertNull(state.copy(detail = "Offline").transportCommand("toggle"))
        }
    }

    @Test fun yandexAcknowledgementConfirmsOnlyThePress() {
        val yandex = MacMediaState(player = "Yandex Music", detail = "", controls = setOf("previous", "toggle", "next"))
        for (playing in listOf(false, true)) {
            val state = yandex.copy(playing = playing, title = "Possibly stale")
            assertEquals(MediaFeedback.PRESS_ACCEPTED, state.commandFeedback(true))
            assertEquals(R.string.yandex_press_accepted, state.commandFeedback(true).message)
            assertEquals(R.string.yandex_press_caption, state.commandFeedback(true).caption)
            assertEquals(MediaFeedback.REJECTED, state.commandFeedback(false))
        }
        for (player in listOf("Music", "Spotify")) {
            assertEquals(MediaFeedback.ACCEPTED, yandex.copy(player = player).commandFeedback(true))
            assertEquals(MediaFeedback.REJECTED, yandex.copy(player = player).commandFeedback(false))
        }
    }

    @Test fun yandexMusicHonorsTheMacButtonAllowlist() {
        val supplied = listOf("toggle", "next", "seek", "shell", 1)
        assertEquals(setOf("toggle", "next"), enabledMediaControls("Yandex Music", "", supplied))
        assertTrue(enabledMediaControls("Yandex Music", "", null).isEmpty())
        assertTrue(enabledMediaControls("Yandex Music", "", listOf("volume")).isEmpty())
        assertTrue(enabledMediaControls("Yandex Music", "Open player", supplied).isEmpty())
        assertTrue(enabledMediaControls("Yandex Music", "", List(6) { "toggle" }).isEmpty())
        assertTrue(enabledMediaControls("Unknown", "", supplied).isEmpty())
    }

    @Test fun legacyPlayersStillWorkWithoutCapabilityLists() {
        for (player in listOf("Music", "Spotify")) {
            assertEquals(setOf("previous", "toggle", "next", "seek", "volume"), enabledMediaControls(player, "", null))
            assertTrue(enabledMediaControls(player, "Permission needed", null).isEmpty())
            val state = MacMediaState(player = player, title = "Track", artist = "Artist", detail = "",
                playing = true, position = 58, duration = 124, volume = 42, controls = enabledMediaControls(player, "", null))
            assertFalse(state.buttonsOnly)
            assertEquals(state.copy(sampleMs = 5000), state.sampledAfter(MacMediaState(), 5000))
            assertEquals("volume", state.transportCommand("volume"))
            assertEquals("seek", state.transportCommand("seek"))
            assertEquals("pause", state.transportCommand("pause"))
        }
    }

    @Test fun encryptedRequestSequenceRejectsReplayIndependentlyOfOuterMessageId() {
        val sequence = QuickRequestSequence()
        assertTrue(sequence.accept("media", 4))
        assertFalse(sequence.accept("media", 4))
        assertFalse(sequence.accept("media", 3))
        assertTrue(sequence.accept("links", 1))
        assertTrue(sequence.accept("media", 5))
        assertFalse(sequence.accept("other", 6))
        assertFalse(sequence.accept("media", Long.MAX_VALUE))
    }
    @Test fun webLinksAllowOnlyExplicitBrowserNavigation() {
        listOf("https://example.com/path?q=one#two", "http://localhost:8080/", "https://[::1]/").forEach {
            assertEquals(it, validatedWebLink(it))
        }
        assertEquals("https://example.com", validatedWebLink("  https://example.com\n"))
        listOf("", "file:///etc/passwd", "javascript:alert(1)", "tel:+12345678", "bridgey://call", "https://",
            "https://user:pass@example.com", "https://example.com:0", "https://example.com:65536",
            "https://exa mple.com", "https://example.com/\nfoo", "https://example.com/\\evil",
            "https://example.com/\u0000", "https://example.com/" + "a".repeat(4096)).forEach {
            assertNull("Unsafe or oversized link: ${it.take(60)}", validatedWebLink(it))
        }
    }

    @Test fun newFeaturesAreNotAdvertisedByLegacyPeers() {
        assertFalse(featureEnabledByLegacyPeer(BridgeyFeature.LINKS))
        assertFalse(featureEnabledByLegacyPeer(BridgeyFeature.MEDIA))
    }

    @Test fun newComponentsCannotBeInvokedByArbitraryApplications() {
        val ns = "http://schemas.android.com/apk/res/android"
        val doc = DocumentBuilderFactory.newInstance().apply { isNamespaceAware = true }
            .newDocumentBuilder().parse(File("src/main/AndroidManifest.xml"))
        val activities = doc.getElementsByTagName("activity")
        val confirmation = (0 until activities.length).map { activities.item(it) }.first {
            it.attributes.getNamedItemNS(ns, "name")?.nodeValue == ".ConfirmCallActivity"
        }
        assertEquals("false", confirmation.attributes.getNamedItemNS(ns, "exported").nodeValue)
        val services = doc.getElementsByTagName("service")
        val tile = (0 until services.length).map { services.item(it) }.first {
            it.attributes.getNamedItemNS(ns, "name")?.nodeValue == ".ClipboardTileService"
        }
        assertEquals("android.permission.BIND_QUICK_SETTINGS_TILE", tile.attributes.getNamedItemNS(ns, "permission").nodeValue)
    }
}
