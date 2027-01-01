package dev.bridgey.android

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import org.junit.Assert.*
import org.junit.Test

class PhoneGesturesTest {
    @Test fun clicksAreScopedToOneApprovedLiveProjection() {
        val scope = CoroutineScope(Dispatchers.Unconfined)
        try {
            val sent = mutableListOf<Message>()
            val delivered = mutableListOf<PhoneGesture>()
            val screen = ScreenShare(scope)
            screen.bind("lan", false, false, touch = true, autoView = true, sink = sent::add)
            screen.request(control = true)
            val id = screen.state.value.token
            assertFalse(screen.enableGestures(id, delivered::add))
            screen.receive(Message("screen.accept", "lan", transferId = id))
            assertFalse(screen.enableGestures(id, delivered::add))
            assertTrue(screen.startCapture(id))
            assertTrue(screen.enableGestures(id, delivered::add))
            assertFalse(screen.enableGestures(id, delivered::add))
            assertTrue(screen.refreshGestures(id))
            val ticket = sent.single { it.kind == "screen.touch.ready" }.touch!!
            val click = Message("screen.touch", "lan", transferId = id, sequence = 1,
                touch = "$ticket,5000,5000,5000,5000,50")
            screen.receive(click.copy(sessionId = "stale"))
            screen.receive(click.copy(transferId = "wrong"))
            screen.receive(click.copy(touch = "wrong,5000,5000,5000,5000,50"))
            assertTrue(delivered.isEmpty())
            screen.receive(Message.decode(click.encode()))
            screen.receive(click)
            assertEquals(listOf(PhoneGesture(5000,5000,5000,5000,50)), delivered)
            assertTrue(screen.refreshGestures(id, allowed = false))
            assertEquals("screen.touch.paused", sent.last().kind)
            screen.receive(click.copy(sequence = 2))
            assertEquals(1, delivered.size)
            screen.stop(id)
            assertFalse(screen.refreshGestures(id))
            screen.request()
            val next = screen.state.value.token
            screen.receive(Message("screen.accept", "lan", transferId = next))
            assertTrue(screen.startCapture(next))
            assertFalse(screen.enableGestures(next, delivered::add))
            screen.receive(click.copy(transferId = next, sequence = 2))
            screen.disconnect()
            screen.receive(click.copy(sequence = 3))
            assertEquals(1, delivered.size)
            screen.bind("older", sent::add)
            screen.request(control = true)
            assertEquals(ScreenPhase.READY, screen.state.value.phase)
        } finally { scope.cancel() }
    }

    @Test fun inputIsBoundedFreshAndNotReplayed() {
        val gate = PhoneGestureGate()
        val key = gate.issue(1000)
        val message = "$key,200,6000,200,1000,225"
        assertNull(gate.accept(0, message, 1100))
        assertNull(gate.accept(1, "$key,10001,1000,500,500,55", 1100))
        assertNull(gate.accept(1, "$key,500,1000,500,500,451", 1100))
        assertNull(gate.accept(1, "$key,500,-1000,500,500,55", 1100))
        assertNull(gate.accept(1, "$key,500,1000,500,500,55,1", 1100))
        assertEquals(PhoneGesture(200,6000,200,1000,225), gate.accept(1, message, 1100))
        assertNull(gate.accept(1, message, 1200))
        assertNull(gate.accept(2, message, 1150))
        assertNull(gate.accept(2, message, 1600))
        assertNull(gate.accept(3, message, 3001))
        gate.issue(3050)
        gate.issue(3100)
        assertNull(gate.accept(4, message, 3100))
    }

    @Test fun sensitiveSurfacesRejectGestures() {
        val app = "dev.bridgey.android"
        for (blocked in listOf(null, "", "android", app, "com.android.systemui", "com.android.settings",
            "com.google.android.permissioncontroller", "com.android.packageinstaller")) {
            assertFalse(allowsPhoneInput(blocked, app))
        }
        assertTrue(allowsPhoneInput("dev.sample.notes", app))
    }
}
