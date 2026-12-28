package dev.bridgey.android

import org.junit.Assert.*
import org.junit.Test

class MediaSlidersTest {
    private val track = MacMediaState(player = "Music", title = "Demo", detail = "", playing = true,
        position = 12, duration = 180, volume = 15, controls = enabledMediaControls("Music", "", null))
    private val sliders = MediaSliders().apply { sample(track, 1000) }

    @Test fun seekContinuesThroughAcknowledgementAndStaleSamples() {
        assertTrue(sliders.preview("seek", 70, 2000))
        assertEquals(70_000L, sliders.displayed.positionMs(2000))
        sliders.sample(track, 2070)
        val expire = checkNotNull(sliders.result("seek", true))
        sliders.sample(track.copy(position = 13), 2200)
        assertEquals(70_200L, sliders.displayed.positionMs(2200))
        sliders.sample(track.copy(position = 71), 3200)
        assertEquals(71_200L, sliders.displayed.positionMs(3200))
        // A subsequent real seek from the Mac takes effect immediately.
        sliders.sample(track.copy(position = 3), 3350)
        expire()
        assertEquals(3_000L, sliders.displayed.positionMs(3350))
    }

    @Test fun staleTimeoutCannotUndoANewerVolumeOrAnIndependentSeek() {
        sliders.preview("volume", 35, 1010)
        val expireFirst = checkNotNull(sliders.result("volume", true))
        sliders.preview("volume", 62, 1150)
        sliders.preview("seek", 32, 1200)
        sliders.sample(track.copy(volume = 35), 1300)
        expireFirst()
        assertEquals(62, sliders.displayed.volume)
        assertEquals(32, sliders.displayed.position)
        assertNull(sliders.result("seek", false))
        assertEquals(12, sliders.displayed.position)
        assertEquals(62, sliders.displayed.volume)
        sliders.result("volume", true)
        sliders.sample(track.copy(volume = 62), 1400)
        sliders.sample(track.copy(volume = 78), 1410)
        assertEquals(78, sliders.displayed.volume)
    }

    @Test fun acceptedButUnconfirmedFallsBackToLatestRealSample() {
        sliders.preview("seek", 95, 2000)
        val expire = checkNotNull(sliders.result("seek", true))
        sliders.sample(track.copy(position = 14), 3000)
        assertEquals(95, sliders.displayed.position)
        expire()
        assertEquals(15_000L, sliders.displayed.positionMs(4000))
        sliders.preview("volume", 67, 4050)
        sliders.clear()
        assertEquals(15, sliders.displayed.volume)
    }

    @Test fun pausedSpotifySeekStaysStillAndNextTrackClearsBothRequests() {
        val paused = track.copy(player = "Spotify", playing = false)
        sliders.sample(paused, 1050)
        sliders.preview("seek", 75, 1100)
        sliders.result("seek", true)
        sliders.sample(paused, 1200)
        assertEquals(75_000L, sliders.displayed.positionMs(1700))
        sliders.preview("volume", 48, 1710)
        sliders.sample(paused.copy(title = "Other", position = 0), 1800)
        assertEquals(0, sliders.displayed.position)
        assertEquals(15, sliders.displayed.volume)
        sliders.reset()
        assertEquals(MacMediaState(), sliders.displayed)
    }

    @Test fun controlsAndRangesAreRespectedWhenPlayerChanges() {
        assertFalse(sliders.preview("volume", 101, 1050))
        assertFalse(sliders.preview("seek", -1, 1050))
        assertTrue(sliders.preview("seek", 180, 1100))
        sliders.sample(track.copy(player = "Yandex Music"), 1150)
        assertFalse(sliders.preview("seek", 0, 1200))
        assertFalse(sliders.preview("volume", 0, 1200))
        assertEquals(0, sliders.displayed.duration)
        assertEquals(0, sliders.displayed.position)
    }
}
