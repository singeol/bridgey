package dev.bridgey.android

import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import org.junit.Assert.*
import org.junit.Test

class ScreenShareTest {
    @Test fun onlyLocalOfferFollowedByPeerConsentCanStartCapture() {
        val scope = CoroutineScope(Dispatchers.Unconfined)
        try {
            val sent = mutableListOf<Message>()
            val screen = ScreenShare(scope)
            screen.bind("session", sent::add)
            val token = UUID.randomUUID().toString()
            screen.receive(Message("screen.offer", "session", transferId = token))
            assertFalse(screen.startCapture(token))
            screen.view(token)
            assertEquals(ScreenPhase.VIEWING, screen.state.value.phase)
            assertFalse(screen.startCapture(token))
            screen.stop(token)
            screen.request()
            val id = screen.state.value.token
            assertFalse(screen.startCapture(id))
            screen.receive(Message("screen.accept", "old", transferId = id))
            assertFalse(screen.startCapture(id))
            screen.receive(Message("screen.accept", "session", transferId = id))
            assertTrue(screen.startCapture(id))
            repeat(2) { screen.frame(id, byteArrayOf(1)) }
            assertEquals(1, sent.count { it.kind == "screen.frame" })
            screen.receive(Message("screen.ack", "session", transferId = id, sequence = 0))
            screen.frame(id, byteArrayOf(2))
            assertEquals(2, sent.count { it.kind == "screen.frame" })
            screen.disconnect()
            screen.bind("next", sent::add)
            screen.frame(id, byteArrayOf(3))
            assertEquals(2, sent.count { it.kind == "screen.frame" })
            assertFalse(screen.startCapture(id))
        } finally { scope.cancel() }
    }
}
