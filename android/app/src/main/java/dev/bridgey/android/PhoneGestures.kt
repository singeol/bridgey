package dev.bridgey.android

import java.util.UUID

internal fun allowsPhoneInput(foreground: String?, self: String): Boolean {
    if (foreground.isNullOrBlank() || foreground == self || foreground == "android") return false
    return listOf("com.android.systemui", "com.android.settings", "com.android.permissioncontroller",
        "com.google.android.permissioncontroller", "com.android.packageinstaller", "com.google.android.packageinstaller",
        "com.samsung.android.permissioncontroller", "com.samsung.android.settings").none {
        foreground == it || foreground.startsWith("$it.")
    }
}

// Coordinates refer to the displayed phone image, normalized to 0..10000.
internal data class PhoneGesture(val x: Int, val y: Int, val endX: Int, val endY: Int, val duration: Int) {
    companion object {
        fun parse(fields: List<String>): PhoneGesture? {
            if (fields.size != 5) return null
            val v = fields.map { part ->
                if (part.length !in 1..5 || part.any { it !in '0'..'9' }) return null
                part.toIntOrNull() ?: return null
            }
            if (v.take(4).any { it !in 0..10000 } || v[4] !in 50..450) return null
            return PhoneGesture(v[0], v[1], v[2], v[3], v[4])
        }
    }
}

// One gate per projection. Never persist a permission, queue input for a
// reconnect or accept an old click after the LAN has stalled.
internal class PhoneGestureGate {
    private val tickets = linkedMapOf<String, Long>()
    private var lastSequence = 0L
    private var lastGesture: Long? = null

    fun pause() { tickets.clear() }

    fun issue(now: Long): String {
        while (tickets.size >= 2) tickets.remove(tickets.keys.first())
        return UUID.randomUUID().toString().also { tickets[it] = now }
    }

    fun accept(sequence: Long, payload: String, now: Long): PhoneGesture? {
        if (sequence <= lastSequence || payload.length !in 46..65) return null
        val parts = payload.split(',')
        val issued = tickets[parts.first()] ?: return null
        if (now - issued !in 0..2_000) return null
        val gesture = PhoneGesture.parse(parts.drop(1)) ?: return null
        lastSequence = sequence
        if (lastGesture?.let { now - it < 75 } == true) return null
        lastGesture = now
        return gesture
    }
}
