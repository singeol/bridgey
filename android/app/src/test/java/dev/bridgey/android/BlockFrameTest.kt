package dev.bridgey.android

import java.io.ByteArrayInputStream
import org.junit.Assert.*
import org.junit.Test

class BlockFrameTest {
    @Test fun encryptedBinaryAndTextCanAlternateOnOneConnection() {
        val key = ByteArray(32) { it.toByte() }
        val s = PrivateChannel(key, true)
        val r = PrivateChannel(key, false)
        val bytes = ByteArray(BlockFrame.MAX_BYTES) { it.toByte() }
        val msg = Message("files.chunk", "s", transferId = "t", messageId = "m", sequence = 9, block = bytes)
        val wire = s.sealBytes(BlockFrame.encode(msg))
        assertTrue(wire.length < PrivateChannel.WIRE_LIMIT)
        val reader = ProtocolReader(ByteArrayInputStream(("$wire\r\n" + s.seal("ok") + "\n").toByteArray()))
        val decoded = BlockFrame.decode(r.openBytes(reader.readProtocolLine(PrivateChannel.WIRE_LIMIT)!!))
        assertArrayEquals(bytes, decoded.block)
        assertEquals(9L, decoded.sequence)
        assertEquals("ok", r.open(reader.readProtocolLine(100)!!))
        assertNull(reader.readProtocolLine(100))
        assertTrue(runCatching { r.openBytes("!" + wire.drop(1)) }.isFailure)
        for (invalid in listOf(msg.copy(block = ByteArray(0)), msg.copy(block = bytes + 0),
            msg.copy(kind = "ping.request"), msg.copy(sequence = -1))) {
            assertTrue(runCatching { BlockFrame.encode(invalid) }.isFailure)
        }
        assertTrue(runCatching { ProtocolReader(ByteArrayInputStream(bytes)).readProtocolLine(2) }.isFailure)
    }
}
