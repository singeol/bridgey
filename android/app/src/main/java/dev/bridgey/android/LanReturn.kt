package dev.bridgey.android

import dev.bridgey.core.discovery.DiscoveredPeer
import dev.bridgey.core.discovery.NsdDiscoveryService
import java.io.IOException
import java.net.InetSocketAddress
import java.net.Socket
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.isActive

// Only the usual initiator dials on first discovery. After a live LAN session
// breaks, allow the phone to reach that same Mac if its reverse path is down.
internal data class LanReconnect(val peer: DiscoveredPeer, val reverse: Boolean)

internal fun lanReconnectCandidate(
    peers: List<DiscoveredPeer>, trusted: Set<String>, localId: String, interrupted: String?,
): LanReconnect? {
    for (peer in peers) {
        val id = peer.deviceIdHint ?: continue
        if (id == localId || id !in trusted || peer.platformHint != "macos" ||
            peer.protocolVersionHint != NsdDiscoveryService.PROTOCOL_VERSION ||
            peer.port != 42_458 || peer.host.isNullOrBlank()) continue
        if (interrupted != null && id != interrupted) continue
        if (id == interrupted || localId < id) return LanReconnect(peer, reverse = localId > id)
    }
    return null
}

internal suspend fun Flow<LanReconnect?>.watchIdleLan(
    cooldown: () -> Long,
    wait: suspend (Long) -> Unit = { delay(it) },
    attempt: (LanReconnect) -> Unit,
) {
    distinctUntilChanged().collectLatest { route ->
        if (route == null) return@collectLatest
        // A successful incoming connection or a lost advertisement cancels this wait.
        wait(maxOf(if (route.reverse) 4_000L else 0L, cooldown()))
        while (currentCoroutineContext().isActive) {
            attempt(route)
            // Normally Connecting cancels this block. An incoming socket that
            // closes before the handshake may leave us Idle without a new event.
            wait(maxOf(15_000L, cooldown()))
        }
    }
}

// Track all snapshots, including idle and direct sessions. A state change
// alone must never tear down a manually selected Bluetooth connection.
internal class LanReturnTracker {
    private var previousHosts = emptySet<Pair<String?, String?>>()

    fun update(
        peers: List<DiscoveredPeer>,
        connectedId: String?,
        trustedIds: Set<String>,
        usingBluetooth: Boolean,
        transferring: Boolean = false,
    ): DiscoveredPeer? {
        val previous = previousHosts
        val visible = peers.map { it.deviceIdHint to it.host }.toSet()
        // While transferring, remember disappearances but leave new addresses
        // eligible for the first update after the last file finishes.
        if (usingBluetooth && transferring && connectedId in trustedIds) {
            previousHosts = previous.intersect(visible)
            return null
        }
        previousHosts = visible
        if (!usingBluetooth || connectedId == null || connectedId !in trustedIds) return null
        return peers.firstOrNull {
            it.deviceIdHint == connectedId && !it.host.isNullOrBlank() &&
                (it.deviceIdHint to it.host) !in previous
        }
    }
}

// Unlike manually selected Bluetooth, relay is an automatic fallback. NSD may
// already have resolved the Mac before the relay handshake completes.
internal fun relayLanCandidate(
    peers: List<DiscoveredPeer>,
    relayPeer: String?,
    trustedIds: Set<String>,
    transferring: Boolean,
): DiscoveredPeer? {
    if (transferring || relayPeer == null || relayPeer !in trustedIds) return null
    return peers.firstOrNull {
        it.deviceIdHint == relayPeer && it.platformHint == "macos" &&
            !it.host.isNullOrBlank() && it.port == 42_458
    }
}

// Wi-Fi may not be routable yet when NSD reports an address. Leave time
// for the Mac's reverse probe at four seconds before trying the same IP again.
internal suspend fun Flow<DiscoveredPeer?>.watchRelayLan(
    waitForRetry: suspend (Long) -> Unit = { delay(it) },
    attempt: suspend (DiscoveredPeer) -> Unit,
) {
    distinctUntilChanged().collectLatest { candidate ->
        if (candidate == null) return@collectLatest
        var retryDelay = 8_000L
        while (currentCoroutineContext().isActive) {
            attempt(candidate)
            waitForRetry(retryDelay)
            retryDelay = (retryDelay * 2).coerceAtMost(60_000L)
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
