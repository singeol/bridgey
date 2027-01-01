package dev.bridgey.android

import java.util.Base64
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

// The two ephemeral hello messages contain no installation or pairing data.
// Only the two endpoints can resolve the per-session tag against local trust.
internal class PrivateChannel(sessionKey: ByteArray, initiator: Boolean) {
    companion object {
        const val WIRE_LIMIT = 96 * 1024
        private fun derive(key: ByteArray, label: String): ByteArray =
            Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }
                .doFinal(("bridgey-v2\u0000" + label).toByteArray())
    }

    private val sendKey = derive(sessionKey, if (initiator) "offerer" else "answerer")
    private val receiveKey = derive(sessionKey, if (initiator) "answerer" else "offerer")

    fun tag(id: String, publicKey: String, local: Boolean): String =
        Base64.getEncoder().encodeToString(derive(if (local) sendKey else receiveKey, "tag\u0000$id\u0000$publicKey"))

    fun seal(frame: String): String = sealBytes(frame.toByteArray())

    fun sealBytes(data: ByteArray): String {
        require(data.size in 1..MAX_PROTOCOL_FRAME_BYTES)
        val box = Crypto.encrypt(sendKey, data)
        return box.nonce + box.ciphertext
    }

    fun open(line: String): String = openBytes(line).decodeToString(throwOnInvalidSequence = true)

    fun openBytes(line: String): ByteArray {
        require(line.length in 40..WIRE_LIMIT)
        val data = requireNotNull(Crypto.decrypt(receiveKey, line.take(16), line.drop(16)))
        require(data.size in 1..MAX_PROTOCOL_FRAME_BYTES)
        return data
    }
}
