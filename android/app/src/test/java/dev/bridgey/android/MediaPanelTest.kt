package dev.bridgey.android

import org.junit.Assert.*
import org.junit.Test

class MediaPanelTest {
    private val player = MacMediaState(player = "Spotify", title = "Demo", detail = "",
        controls = enabledMediaControls("Spotify", "", null))
    private val panel = MediaPanel()

    @Test fun noEmptySessionAfterPlayerExit() {
        assertTrue(player.hasPanelContent)
        assertTrue(player.copy(playing = true, title = "").hasPanelContent)
        assertFalse(player.copy(title = "").hasPanelContent)
        assertFalse(player.copy(detail = "Open the player").hasPanelContent)
        assertFalse(player.copy(controls = emptySet()).hasPanelContent)
        assertFalse(MacMediaState().hasPanelContent)
    }

    @Test fun dismissSurvivesUpdatesAndCanBeReversedWithoutSendingCommands() {
        panel.received(player)
        panel.setHidden("Spotify", true)
        panel.received(player.copy(title = "Other track", playing = true))
        assertTrue(panel.hidden.value)
        panel.setHidden("Spotify", false)
        assertFalse(panel.hidden.value)
    }

    @Test fun playerChangeAndReconnectDiscardThePreviousDismissal() {
        panel.received(player)
        panel.setHidden("Spotify", true)
        panel.received(player.copy(player = "Music"))
        panel.setHidden("Spotify", true)
        assertFalse(panel.hidden.value)
        panel.setHidden("Music", true)
        panel.reset()
        panel.received(player.copy(player = "Music"))
        assertFalse(panel.hidden.value)
    }

    @Test fun sameYandexSampleRenewsExpiryEvenIfPlaybackDoesNotChange() {
        val buttons = MacMediaState(player = "Yandex Music", controls = setOf("toggle"), detail = "")
        assertTrue(buttons.hasPanelContent)
        val old = panel.received(buttons)
        panel.setHidden(buttons.player, true)
        val fresh = panel.received(buttons)
        assertFalse(panel.isCurrent(old))
        assertTrue(panel.isCurrent(fresh))
        assertTrue(panel.hidden.value)
        panel.reset()
        assertFalse(panel.isCurrent(fresh))
        assertFalse(panel.hidden.value)
    }

    @Test fun aClosedPlayerCanReturnWithoutRestoringPreviousState() {
        val old = panel.received(player)
        panel.setHidden("Spotify", true)
        panel.received(player.copy(detail = "Not available"))
        assertFalse(panel.isCurrent(old))
        panel.received(player)
        assertFalse(panel.hidden.value)
    }
}
