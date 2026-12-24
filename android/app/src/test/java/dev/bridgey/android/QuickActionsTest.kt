package dev.bridgey.android

import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.*
import org.junit.Test

class QuickActionsTest {
    @Test fun playbackAdvancesBetweenSamplesAndStopsOnPause() {
        val a = MacMediaState(player = "Yandex Music", title = "Example", playing = true, position = 20,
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
        val a = MacMediaState(player = "Yandex Music", detail = "", duration = 100,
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

    @Test fun yandexMusicOnlyEnablesControlsExposedByTheMacPlayer() {
        val supplied = listOf("toggle", "next", "seek", "shell", 1)
        assertEquals(setOf("toggle", "next", "seek"), enabledMediaControls("Yandex Music", "", supplied))
        assertTrue(enabledMediaControls("Yandex Music", "", null).isEmpty())
        assertTrue(enabledMediaControls("Yandex Music", "", listOf("volume")).isEmpty())
        assertEquals(setOf("volume"), enabledMediaControls("Yandex Music", "", listOf("volume"), 5))
        assertTrue(enabledMediaControls("Yandex Music", "Open player", supplied).isEmpty())
        assertTrue(enabledMediaControls("Yandex Music", "", List(6) { "toggle" }).isEmpty())
        assertTrue(enabledMediaControls("Unknown", "", supplied).isEmpty())
    }

    @Test fun legacyPlayersStillWorkWithoutCapabilityLists() {
        for (player in listOf("Music", "Spotify")) {
            assertEquals(setOf("previous", "toggle", "next", "seek", "volume"), enabledMediaControls(player, "", null))
            assertTrue(enabledMediaControls(player, "Permission needed", null).isEmpty())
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
