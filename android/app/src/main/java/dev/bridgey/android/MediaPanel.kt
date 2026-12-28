package dev.bridgey.android

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow

// The Mac samples playback on its 10 s heartbeat. Repeated samples still
// count, even when StateFlow suppresses an identical value (e.g. Yandex).
internal const val MEDIA_SAMPLE_TIMEOUT_MS = 30_000L

internal val MacMediaState.hasPanelContent: Boolean
    get() = hasTransport && (buttonsOnly || playing || title.isNotBlank() || artist.isNotBlank() || duration > 0)

// Only QuickActions mutates this under its lock. A swipe hides the card for
// this player until the user restores it or the player/session changes.
internal class MediaPanel {
    private val mutableHidden = MutableStateFlow(false)
    val hidden = mutableHidden.asStateFlow()
    private var player: String? = null
    private var sample = 0L

    fun received(state: MacMediaState): Long {
        val next = state.player.takeIf { state.hasPanelContent }
        if (next != player) mutableHidden.value = false
        player = next
        return ++sample
    }

    fun setHidden(displayedPlayer: String, value: Boolean) {
        if (player == displayedPlayer) mutableHidden.value = value
    }

    fun isCurrent(id: Long) = id == sample

    fun reset() {
        sample++
        player = null
        mutableHidden.value = false
    }
}
