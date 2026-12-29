package dev.bridgey.android

import dev.bridgey.core.discovery.DiscoveredPeer
import java.net.InetAddress
import java.net.ServerSocket
import org.junit.Assert.*
import org.junit.Test

class LanReturnTest {
    private val tracker = LanReturnTracker()
    private val mac = DiscoveredPeer("test", "mac", "Mac", "macos", 1, "192.168.10.2", 42458)
    private val trusted = setOf("mac", "other")

    @Test fun wifiReturnAfterBluetoothUsesOnlyTheNewlyResolvedTrustedMac() {
        assertNull(tracker.update(listOf(mac), "mac", trusted, false))
        assertNull(tracker.update(emptyList(), null, trusted, false))
        assertNull(tracker.update(emptyList(), "mac", trusted, true))
        val peers = listOf(mac.copy(deviceIdHint = "other"), mac)
        assertEquals(mac, tracker.update(peers, "mac", trusted, true))
        assertNull(tracker.update(peers, "mac", trusted, true))
    }

    @Test fun existingAddressDoesNotOverrideExplicitBluetoothOrRelaySelection() {
        assertNull(tracker.update(listOf(mac), null, trusted, false))
        assertNull(tracker.update(listOf(mac), "mac", trusted, true))
        val moved = mac.copy(host = "192.168.10.3")
        assertEquals(moved, tracker.update(listOf(moved), "mac", trusted, true))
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
