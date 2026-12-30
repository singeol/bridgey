package dev.bridgey.android

import java.io.File
import java.util.Properties
import org.junit.Assert.*
import org.junit.Test

class PrivacyAndUpdateTest {
    @Test fun bothDirectionsMatchMacFixtures() {
        val vectors = Properties().apply {
            File(System.getProperty("bridgey.repoRoot"), "protocol/test-vectors/privacy-v2.properties")
                .reader().use { load(it) }
        }
        val id = "550e8400-e29b-41d4-a716-446655440000"
        val alias = "9ac20760-4017-4e16-a953-11682437ed49"
        val key = ByteArray(32) { it.toByte() }
        val pub = "test-signing-key"
        assertEquals(vectors["hint"], NearbySelection.hint(alias, id, pub))
        for (initiator in listOf(true, false)) {
            val channel = PrivateChannel(key, initiator)
            val other = PrivateChannel(key, !initiator)
            val role = if (initiator) "offerer" else "answerer"
            assertEquals(vectors[role + "Tag"], channel.tag(id, pub, true))
            assertEquals(vectors[role + "Tag"], other.tag(id, pub, false))
            val wire = vectors.getProperty(role + "Frame")
            assertEquals("Bridgey test", other.open(wire))
            assertThrows(IllegalArgumentException::class.java) { channel.open(wire) }
            assertThrows(IllegalArgumentException::class.java) { other.open("plaintext") }
            val full = "A".repeat(MAX_PROTOCOL_FRAME_BYTES)
            val encrypted = channel.seal(full)
            assertTrue(encrypted.length <= PrivateChannel.WIRE_LIMIT)
            assertEquals(full, other.open(encrypted))
            assertThrows(IllegalArgumentException::class.java) { channel.seal(full + "X") }
        }
    }

    @Test fun neverSuggestADowngradeOrAnExternalUpdateForPlay() {
        assertTrue(ReleaseVersion.fromPlay("com.android.vending", null))
        assertTrue(ReleaseVersion.fromPlay(null, "com.android.vending"))
        assertFalse(ReleaseVersion.fromPlay("com.android.packageinstaller", null))
        assertFalse(ReleaseVersion.newer("v0.6.0","0.7.0-alpha.11"))
        assertTrue(ReleaseVersion.newer("v0.7.0","0.7.0-alpha.11"))
        assertFalse(ReleaseVersion.newer("v0.7.0","0.7.0"))
        assertTrue(ReleaseVersion.newer("v0.10.0","0.9.9"))
        for (bad in listOf("v0.7.0-rc.3","v2.00.3","https://example.com/","1.2.3","v1.2.3\n")) {
            assertThrows(IllegalArgumentException::class.java) { ReleaseVersion.newer(bad,"0.7.0") }
        }
    }
}
