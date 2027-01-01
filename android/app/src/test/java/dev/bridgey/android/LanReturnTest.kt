package dev.bridgey.android

import dev.bridgey.core.discovery.DiscoveredPeer
import java.net.InetAddress
import java.net.ServerSocket
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.*
import org.junit.Test

class LanReturnTest {
    private val tracker = LanReturnTracker()
    private val mac = DiscoveredPeer("test", "mac", "Mac", "macos", 1, "192.168.10.2", 42458)
    private val trusted = setOf("mac", "other")

    @Test fun reverseDialIsOnlyForTheInterruptedTrustedSession() {
        val peer = mac.copy(protocolVersionHint = 2)
        assertNull(lanReconnectCandidate(listOf(peer), trusted, "phone", null))
        assertEquals(LanReconnect(peer, reverse = true),
            lanReconnectCandidate(listOf(peer), trusted, "phone", "mac"))
        assertEquals(LanReconnect(peer, reverse = false),
            lanReconnectCandidate(listOf(peer), trusted, "android", null))
        assertNull(lanReconnectCandidate(listOf(peer), trusted, "android", "other"))
        assertNull(lanReconnectCandidate(listOf(peer), emptySet(), "phone", "mac"))
        for (invalid in listOf(mac, peer.copy(host = null), peer.copy(host = ""), peer.copy(port = 443),
            peer.copy(platformHint = "android"), peer.copy(deviceIdHint = "other"))) {
            assertNull(lanReconnectCandidate(listOf(invalid), trusted, "phone", "mac"))
        }
    }

    @Test fun delayedReverseDialIsCancelledOrUsesOnlyTheUpdatedAddress() = runBlocking {
        withTimeout(5_000) {
            val first = LanReconnect(mac.copy(protocolVersionHint = 2), reverse = true)
            val routes = MutableStateFlow<LanReconnect?>(first)
            val waits = Channel<Long>(Channel.UNLIMITED)
            val advance = Channel<Unit>()
            val cancelled = Channel<Unit>(Channel.UNLIMITED)
            val attempts = Channel<LanReconnect>(Channel.UNLIMITED)
            var remaining = 0L
            val watcher = launch {
                routes.watchIdleLan(cooldown = { remaining }, wait = { ms ->
                    waits.send(ms)
                    try { advance.receive() } finally { cancelled.trySend(Unit) }
                }) { attempts.trySend(it) }
            }
            assertEquals(4_000L, waits.receive())
            routes.value = null
            cancelled.receive()
            assertFalse(advance.trySend(Unit).isSuccess)
            assertFalse(attempts.tryReceive().isSuccess)
            remaining = 12_000L
            routes.value = first
            assertEquals(12_000L, waits.receive())
            val latest = first.copy(peer = first.peer.copy(host = "192.168.10.5"))
            routes.value = latest
            cancelled.receive()
            assertEquals(12_000L, waits.receive())
            remaining = 0L
            advance.send(Unit)
            cancelled.receive()
            assertEquals(latest, attempts.receive())
            assertEquals(15_000L, waits.receive())
            routes.value = null
            cancelled.receive()
            assertFalse(advance.trySend(Unit).isSuccess)
            watcher.cancelAndJoin()
        }
    }

    @Test fun wifiReturnAfterBluetoothUsesOnlyTheNewlyResolvedTrustedMac() {
        assertNull(tracker.update(listOf(mac), "mac", trusted, false))
        assertNull(tracker.update(emptyList(), null, trusted, false))
        assertNull(tracker.update(emptyList(), "mac", trusted, true))
        val peers = listOf(mac.copy(deviceIdHint = "other"), mac)
        assertEquals(mac, tracker.update(peers, "mac", trusted, true))
        assertNull(tracker.update(peers, "mac", trusted, true))
    }

    @Test fun wifiDiscoveredMidTransferIsRetriedOnceWhenBluetoothFilesFinish() {
        assertNull(tracker.update(listOf(mac), "mac", trusted, true, transferring = true))
        assertNull(tracker.update(listOf(mac), "mac", trusted, true, transferring = true))
        assertEquals(mac, tracker.update(listOf(mac), "mac", trusted, true))
        assertNull(tracker.update(listOf(mac), "mac", trusted, true))
        assertNull(tracker.update(listOf(mac), "mac", trusted, true, transferring = true))
        assertNull(tracker.update(listOf(mac), "mac", trusted, true))
        assertNull(tracker.update(emptyList(), "mac", trusted, true, transferring = true))
        assertNull(tracker.update(listOf(mac), "mac", trusted, true, transferring = true))
        assertNull(tracker.update(emptyList(), "mac", trusted, true))
    }

    @Test fun existingAddressDoesNotOverrideExplicitBluetoothSelection() {
        assertNull(tracker.update(listOf(mac), null, trusted, false))
        assertNull(tracker.update(listOf(mac), "mac", trusted, true))
        val moved = mac.copy(host = "192.168.10.3")
        assertEquals(moved, tracker.update(listOf(moved), "mac", trusted, true))
    }

    @Test fun relayCanReturnWhenWifiWasResolvedBeforeTheHandshake() {
        assertNull(tracker.update(listOf(mac), null, trusted, false))
        assertEquals(mac, relayLanCandidate(listOf(mac), "mac", trusted, false))
        assertNull(relayLanCandidate(listOf(mac), "mac", trusted, true))
        assertEquals(mac, relayLanCandidate(listOf(mac), "mac", trusted, false))
        assertNull(relayLanCandidate(listOf(mac), null, trusted, false))
    }

    @Test fun relayNeverSwitchesToAnotherDeviceOrAnUnusableEndpoint() {
        assertNull(relayLanCandidate(listOf(mac), "mac", emptySet(), false))
        assertNull(relayLanCandidate(listOf(mac), "other", trusted, false))
        val bad = listOf(mac.copy(port = 443), mac.copy(platformHint = "android"),
            mac.copy(host = null), mac.copy(host = ""), mac.copy(port = null))
        assertNull(relayLanCandidate(bad, "mac", trusted, false))
        assertEquals(mac, relayLanCandidate(bad + mac, "mac", trusted, false))
    }

    @Test fun cachedAddressRetriesWithoutDiscoveryAndStopsWhenTheRouteChanges() = runBlocking {
        withTimeout(5_000) {
            val candidates = MutableStateFlow<DiscoveredPeer?>(mac)
            val attempts = Channel<DiscoveredPeer>(Channel.UNLIMITED)
            val waits = Channel<Long>(Channel.UNLIMITED)
            val advance = Channel<Unit>()
            val cancelled = Channel<Unit>(Channel.UNLIMITED)
            val watcher = launch {
                candidates.watchRelayLan(waitForRetry = { millis ->
                    waits.send(millis)
                    try { advance.receive() } finally { cancelled.trySend(Unit) }
                }) { attempts.send(it) }
            }
            // Advance virtual delays without publishing another discovery event.
            for (millis in listOf(8_000L, 16_000L, 32_000L, 60_000L, 60_000L)) {
                assertEquals(mac, attempts.receive())
                assertEquals(millis, waits.receive())
                advance.send(Unit)
                cancelled.receive()
            }
            assertEquals(mac, attempts.receive())
            assertEquals(60_000L, waits.receive())
            candidates.value = null
            cancelled.receive()
            assertFalse(advance.trySend(Unit).isSuccess)
            val moved = mac.copy(host = "192.168.10.3")
            candidates.value = moved
            assertEquals(moved, attempts.receive())
            assertEquals(8_000L, waits.receive())
            watcher.cancelAndJoin()
        }
    }

    @Test fun disappearingCandidateCancelsAnInFlightProbe() = runBlocking {
        withTimeout(5_000) {
            val candidates = MutableStateFlow<DiscoveredPeer?>(mac)
            val started = Channel<Unit>()
            val stopped = Channel<Unit>(Channel.UNLIMITED)
            val watcher = launch {
                candidates.watchRelayLan {
                    started.send(Unit)
                    try { awaitCancellation() } finally { stopped.trySend(Unit) }
                }
            }
            started.receive()
            candidates.value = null
            stopped.receive()
            watcher.cancelAndJoin()
        }
    }

    @Test fun ignoresUntrustedOtherAndUnresolvedDevices() {
        assertNull(tracker.update(listOf(mac), "mac", emptySet(), true))
        assertNull(tracker.update(listOf(mac), "mac", trusted, true))
        assertNull(tracker.update(listOf(mac.copy(host = null)), "mac", trusted, true))
        assertNull(tracker.update(listOf(mac), "other", trusted, true))
    }

    @Test fun preflightSendsNoPayloadAndDetectsAnUnavailableListener() {
        val loopback = InetAddress.getLoopbackAddress()
        val port = ServerSocket(0, 1, loopback).use { server ->
            server.soTimeout = 2_500
            assertTrue(lanListenerReachable(loopback.hostAddress!!, server.localPort))
            server.accept().use { socket ->
                socket.soTimeout = 2_500
                assertEquals(-1, socket.getInputStream().read())
            }
            server.localPort
        }
        assertFalse(lanListenerReachable(loopback.hostAddress!!, port))
    }
}
