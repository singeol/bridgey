package dev.bridgey.android

import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import org.junit.Assert.*
import org.junit.Test

class ScreenVideoTest {
    @Test fun windowIsBoundedAndResumesOnlyAtAKeyFrame() {
        val w = VideoWindow(VideoPreset.QUALITY)
        assertFalse(w.admit(0, false, 0))
        repeat(4) { assertTrue(w.admit(it.toLong(), it == 0, 0)) }
        assertFalse(w.admit(4, false, 150))
        val reduced = w.bitrate
        assertTrue(reduced < VideoPreset.QUALITY.ceiling)
        repeat(4) { w.ack(it.toLong(), 180) }
        assertFalse(w.admit(4, false, 200))
        repeat(30) {
            val t = 500L + it * 33
            assertTrue(w.admit(it + 4L, it == 0, t))
            w.ack(it + 4L, t + 25)
        }
        assertTrue(w.bitrate > reduced)
        assertTrue(w.bitrate <= VideoPreset.QUALITY.ceiling)
    }

    @Test fun assemblyBoundsAndAnnexB() {
        val unit = VideoUnit(960, 540, ByteArray(VideoUnit.LIMIT) { it.toByte() })
        val parts = unit.parts()
        val a = VideoUnit.Assembly()
        assertTrue(runCatching { a.append(parts[1]) }.isFailure)
        assertTrue(runCatching { a.append(parts[0].copyOf(10)) }.isFailure)
        assertTrue(runCatching { unit.copy(width = 1602).parts() }.isFailure)
        val complete = parts.mapNotNull { a.append(it) }.single()
        assertArrayEquals(unit.bytes, complete.bytes)
        val headers = byteArrayOf(0,0,0,1,64,1, 0,0,1,66,1, 0,0,0,1,68,1)
        assertArrayEquals(headers, hevcHeaders(headers + byteArrayOf(0,0,0,1,38,1)))
        assertTrue(runCatching { hevcHeaders(headers) }.isFailure)
    }

    @Test fun videoRequiresMatchingApprovalAndDoesNotRestartAfterCodecFailure() {
        val scope = CoroutineScope(Dispatchers.Unconfined)
        try {
            val sent = mutableListOf<Message>()
            val screen = ScreenShare(scope)
            screen.bind("lan", true, true, sent::add)
            screen.request(VideoPreset.QUALITY)
            val token = screen.state.value.token
            assertEquals("screen.hevc.offer", sent.last().kind)
            screen.receive(Message("screen.accept", "lan", transferId = token))
            assertFalse(screen.startCapture(token))
            screen.receive(Message("screen.hevc.accept", "lan", transferId = token))
            assertTrue(screen.startCapture(token))
            assertEquals(VideoPreset.QUALITY, screen.state.value.preset)
            screen.videoFailed(token)
            assertFalse(screen.startCapture(token))
            assertEquals("screen.hevc.failed", sent.last().kind)
            screen.request()
            assertEquals("screen.offer", sent.last().kind)
            screen.disconnect()
            assertNull(screen.videoFrame(token, VideoUnit(960, 540, byteArrayOf(1)), true))
        } finally { scope.cancel() }
    }

    @Test fun confirmationFollowsSurfaceAndRendering() {
        val scope = CoroutineScope(Dispatchers.Unconfined)
        try {
            val sent = mutableListOf<Message>()
            val screen = ScreenShare(scope)
            screen.bind("lan", false, true, sent::add)
            val token = UUID.randomUUID().toString()
            screen.receive(Message("screen.hevc.offer", "lan", transferId = token))
            screen.view(token)
            assertTrue(sent.isEmpty())
            var decoded = 0
            screen.attach(token) { _, _ -> decoded++ }
            assertEquals("screen.hevc.accept", sent.last().kind)
            val unit = VideoUnit(960, 540, ByteArray(91000))
            for (p in unit.parts()) screen.receive(Message("screen.frame", "lan", transferId = token, sequence = 0, block = p))
            assertEquals(1, decoded)
            screen.rendered("other", 0)
            assertEquals(1, sent.size)
            screen.rendered(token, 0)
            assertEquals("screen.ack", sent.last().kind)
            screen.rendered(token, 0)
            assertEquals(2, sent.size)
        } finally { scope.cancel() }
    }

    @Test fun migrationOnlyDuringFirstThirtyDays() {
        assertFalse(Migration07.withinWindow(20, 19))
        assertTrue(Migration07.withinWindow(20, 20))
        assertFalse(Migration07.withinWindow(20, 20 + 30L * 86400000))
    }
}
