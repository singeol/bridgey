package dev.bridgey.android

import kotlin.math.abs

// Mac commands are acknowledged before the player is sampled. Keep each thumb
// at its last requested value across that gap, including coalesced requests.
// All calls are made under QuickActions' lock.
internal class MediaSliders {
    private class Target(val value: Int, val atMs: Long, var accepted: Boolean = false)
    private val targets = mutableMapOf<String, Target>()
    private var remote = MacMediaState()

    val displayed: MacMediaState
        get() {
            if (targets.isEmpty()) return remote
            val seek = targets["seek"]
            return remote.copy(
                position = seek?.value ?: remote.position,
                sampleMs = seek?.atMs ?: remote.sampleMs,
                volume = targets["volume"]?.value ?: remote.volume,
            )
        }

    fun preview(action: String, value: Int, nowMs: Long): Boolean {
        if (action !in remote.controls) return false
        val limit = when (action) {
            "seek" -> remote.duration
            "volume" -> 100
            else -> return false
        }
        if (value !in 0..limit) return false
        targets[action] = Target(value, nowMs)
        return true
    }

    // Only the latest request for this slider can be rejected or expire.
    fun result(action: String, accepted: Boolean): (() -> Unit)? {
        val target = targets[action] ?: return null
        if (!accepted) {
            targets.remove(action)
            return null
        }
        target.accepted = true
        return { targets.remove(action, target) }
    }

    fun sample(incoming: MacMediaState, nowMs: Long) {
        if (!incoming.sameTrack(remote) || !incoming.hasTransport) clear()
        targets.keys.retainAll(incoming.controls)
        val seek = targets["seek"]
        val expected = displayed
        val matchesSeek = seek?.accepted == true && if (incoming.playing) {
            abs(incoming.position * 1000L - expected.positionMs(nowMs)) < 1000
        } else incoming.position == seek.value
        // Anchor a confirmed seek to the gesture, even if it returns to the
        // same integer second as an older, unrelated sample.
        remote = incoming.sampledAfter(if (matchesSeek) expected else remote, nowMs)
        if (matchesSeek) targets.remove("seek")
        val volume = targets["volume"]
        if (volume?.accepted == true && incoming.volume == volume.value) targets.remove("volume")
    }

    fun clear() = targets.clear()

    fun reset() {
        clear()
        remote = MacMediaState()
    }
}
