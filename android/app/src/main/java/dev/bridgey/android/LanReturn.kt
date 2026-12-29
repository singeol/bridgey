package dev.bridgey.android

import dev.bridgey.core.discovery.DiscoveredPeer
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket

// Track all snapshots, including idle and direct sessions. A state change
// alone must never tear down a manually selected Bluetooth connection.
internal class LanReturnTracker {
    private var previousHosts = emptySet<Pair<String?, String?>>()

    fun update(
        peers: List<DiscoveredPeer>,
        connectedId: String?,
        trustedIds: Set<String>,
        usingBluetoothOrRelay: Boolean,
    ): DiscoveredPeer? {
        val previous = previousHosts
        previousHosts = peers.map { it.deviceIdHint to it.host }.toSet()
        if (!usingBluetoothOrRelay || connectedId == null || connectedId !in trustedIds) return null
        return peers.firstOrNull {
            it.deviceIdHint == connectedId && !it.host.isNullOrBlank() &&
                (it.deviceIdHint to it.host) !in previous
        }
    }
}

// A multicast discovery result can survive client isolation. Send no data
// on this socket. The real connection must still verify the trusted Mac.
internal fun lanListenerReachable(host: String, port: Int): Boolean = try {
    Socket().use { it.connect(InetSocketAddress(host, port), 1_800) }
    true
} catch (_: IOException) {
    false
} catch (_: SecurityException) {
    false
}
