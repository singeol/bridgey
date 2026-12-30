package dev.bridgey.android

import dev.bridgey.core.discovery.DiscoveredPeer
import java.security.MessageDigest
import java.util.Base64

// Scope the user's tap to this discovery result and this attempt. A TXT
// record only constrains the selection. It cannot authenticate the peer.
internal class NearbySelection private constructor(val id: String, private val fingerprint: String) {
    fun matches(deviceId: String, verifiedKey: String) =
        fingerprint == hint(id, deviceId, verifiedKey)

    companion object {
        fun hint(alias: String, deviceId: String, publicKey: String) =
            fingerprintOf("bridgey-nearby-v2\u0000$alias\u0000$deviceId\u0000$publicKey")

        fun fingerprintOf(publicKey: String): String = Base64.getEncoder().encodeToString(
            MessageDigest.getInstance("SHA-256").digest(publicKey.toByteArray(Charsets.UTF_8)),
        )

        fun fromTap(peer: DiscoveredPeer, trusted: Set<String>): NearbySelection? {
            val id = peer.deviceIdHint ?: return null
            val fingerprint = peer.pairingFingerprint ?: return null
            if (id in trusted || peer.platformHint != "macos" || peer.port != 42458) return null
            return NearbySelection(id, fingerprint)
        }
    }
}
