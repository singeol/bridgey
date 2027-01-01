package dev.bridgey.android

// Only inside an authenticated directional channel. The bounded JSON header
// has no payload, and a single LF separates it from arbitrary binary data.
internal object BlockFrame {
    const val CAPABILITY = "binary_chunks_v1"
    const val MAX_BYTES = 60 * 1024
    private const val HEADER = 512
    private const val MARKER: Byte = 1

    private fun validate(m: Message, size: Int) {
        require((m.kind == "files.chunk" || m.kind == "screen.frame") && size in 1..MAX_BYTES &&
            m.messageId != null && m.transferId != null && (m.sequence ?: -1) >= 0 &&
            m.nonce == null && m.ciphertext == null)
    }

    fun encode(message: Message): ByteArray {
        val body = requireNotNull(message.block)
        validate(message, body.size)
        val header = message.encode().toByteArray()
        require(header.size in 1..HEADER)
        val frame = ByteArray(header.size + 2 + body.size)
        frame[0] = MARKER
        header.copyInto(frame, 1)
        frame[header.size + 1] = 10
        body.copyInto(frame, header.size + 2)
        return frame
    }

    fun decode(frame: ByteArray): Message {
        if (frame.firstOrNull() != MARKER) return Message.decode(frame.decodeToString(throwOnInvalidSequence = true))
        val split = frame.indexOf(10)
        require(split in 2..HEADER + 1)
        val message = Message.decode(frame.decodeToString(1, split, throwOnInvalidSequence = true))
        validate(message, frame.size - split - 1)
        return message.copy(block = frame.copyOfRange(split + 1, frame.size))
    }
}
