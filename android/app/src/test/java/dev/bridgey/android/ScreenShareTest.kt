package dev.bridgey.android

import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import org.junit.Assert.*
import org.junit.Test

class ScreenShareTest {
    @Test fun onlyLiveBackgroundInvitationsNotifyAndStaleTapsCannotAccept() {
        val scope = CoroutineScope(Dispatchers.Unconfined)
        try {
            val sent = mutableListOf<Message>()
            val screen = ScreenShare(scope)
            screen.bind("session", sent::add)
            val first = UUID.randomUUID().toString()
            val next = UUID.randomUUID().toString()
            fun notification() = screenInviteToken(screen.state.value, visible = false)
            assertNull(notification())
            screen.receive(Message("screen.offer", "session", transferId = first))
            assertEquals(first, notification())
            assertNull(screenInviteToken(screen.state.value, visible = true))
            screen.receive(Message("screen.stop", "session", transferId = first))
            assertNull(notification())
            screen.receive(Message("screen.offer", "session", transferId = next))
            screen.view(first)
            assertEquals(next, notification())
            assertTrue(sent.isEmpty())
            screen.stop(next)
            assertNull(notification())
            assertEquals("screen.stop", sent.single().kind)
            screen.receive(Message("screen.offer", "session", transferId = first))
            screen.disconnect()
            assertNull(notification())
            screen.view(first)
            assertEquals(1, sent.size)
        } finally { scope.cancel() }
    }

    @Test fun onlyIncomingOffersShowThePrompt() {
        for (phase in ScreenPhase.entries) {
            val token = screenInviteToken(ScreenStatus(phase, "id"), visible = false)
            assertEquals(phase == ScreenPhase.INVITED, token != null)
        }
    }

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
