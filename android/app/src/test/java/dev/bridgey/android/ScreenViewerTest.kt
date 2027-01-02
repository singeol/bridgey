package dev.bridgey.android

import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import org.junit.After
import org.junit.Assert.*
import org.junit.Test

class ScreenViewerTest {
    private val scope = CoroutineScope(Dispatchers.Unconfined)
    private val sent = mutableListOf<Message>()
    private val screen = ScreenShare(scope)
    private val token = UUID.randomUUID().toString()
    private val frames = mutableListOf<Long>()
    private val first = VideoReceiver { seq, _ -> frames.add(seq) }
    private val second = VideoReceiver { seq, _ -> frames.add(seq) }

    @After fun close() { scope.cancel() }

    private fun receive(kind: String, seq: Long = 0, bytes: ByteArray? = null, id: String = token) =
        screen.receive(Message("screen.$kind", "lan", transferId = id, sequence = seq, block = bytes))

    private fun start(video: Boolean = true, modern: Boolean = true) {
        screen.bind("lan", false, true, touch = false, autoView = false, viewerPause = modern, sink = sent::add)
        receive(if (video) "hevc.offer" else "offer")
        screen.view(token)
        if (video) screen.attach(token, first)
    }

    private fun picture(seq: Long, bytes: ByteArray = byteArrayOf(1)) {
        VideoUnit(960, 540, bytes).parts().forEach { receive("frame", seq, it) }
    }

    @Test fun rotationDuringSplitPictureKeepsConsentAndDoesNotReuseDecoder() {
        start()
        picture(0)
        val parts = VideoUnit(960, 540, ByteArray(91000)).parts()
        receive("frame", 1, parts.first())
        screen.detach(token, first)
        screen.detach(token, first)
        screen.rendered(token, 0)
        screen.attach(token, second)
        screen.decoderFailed(token, first)
        receive("frame", 1, parts.last())
        assertEquals(listOf("screen.hevc.accept", "screen.viewer.pause", "screen.viewer.resume"), sent.map { it.kind })
        assertEquals(listOf(1L, 1L), sent.drop(1).map { it.sequence })
        assertEquals(listOf(0L), frames)
        receive("viewer.resumed", 1)
        picture(2)
        screen.rendered(token, 2)
        assertEquals(listOf(0L, 2L), frames)
        assertEquals("screen.ack", sent.last().kind)
        assertEquals(2L, sent.last().sequence)
        assertEquals(ScreenPhase.VIEWING, screen.state.value.phase)
        assertEquals(token, screen.state.value.token)
    }

    @Test fun rapidSurfaceChangesIgnoreStaleEventsAndStopIsFinal() {
        start()
        screen.attach(token, second)
        screen.detach(token, first)
        screen.detach(token, second)
        screen.attach(token, first)
        receive("viewer.resumed", 1)
        receive("viewer.resumed", 2, id = UUID.randomUUID().toString())
        picture(0)
        assertTrue(frames.isEmpty())
        receive("viewer.resumed", 2)
        picture(1)
        assertEquals(listOf(1L), frames)
        screen.detach(token, first)
        receive("stop")
        screen.attach(token, second)
        receive("viewer.resumed", 3)
        assertEquals(ScreenPhase.READY, screen.state.value.phase)
        assertEquals(2, sent.count { it.kind == "screen.viewer.resume" })
        assertEquals(1, sent.count { it.kind == "screen.hevc.accept" })
    }

    @Test fun lockAndReturnDoesNotRestartAfterDisconnect() {
        start()
        screen.detach(token, first)
        picture(0)
        assertTrue(frames.isEmpty())
        screen.disconnect()
        screen.attach(token, second)
        assertEquals(ScreenPhase.OFF, screen.state.value.phase)
        assertEquals("screen.viewer.pause", sent.last().kind)
    }

    @Test fun jpegSuspendsWithoutDecodingOrReaccepting() {
        start(video = false)
        screen.jpegVisible(token, false)
        receive("frame", 0, byteArrayOf(1))
        screen.jpegVisible(token, true)
        screen.jpegVisible(token, true)
        receive("viewer.resumed", 1)
        screen.stop(token)
        screen.jpegVisible(token, true)
        assertEquals(listOf("screen.accept", "screen.viewer.pause", "screen.viewer.resume", "screen.stop"),
            sent.map { it.kind })
    }

    @Test fun olderMacDrainsUntilFreshKeyframe() {
        start(modern = false)
        picture(0)
        screen.detach(token, first)
        picture(1)
        screen.attach(token, second)
        picture(2, byteArrayOf(0,0,1,2,1,1))
        picture(3, byteArrayOf(0,0,1,64,1, 0,0,1,66,1, 0,0,1,68,1, 0,0,1,38,1,1))
        assertEquals(listOf(0L, 3L), frames)
        assertEquals(listOf(0L, 1L, 2L), sent.drop(1).map { it.sequence })
        assertTrue(sent.drop(1).all { it.kind == "screen.ack" })
    }
}
