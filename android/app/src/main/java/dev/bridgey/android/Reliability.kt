package dev.bridgey.android

import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import kotlin.math.min

internal const val MAX_PROTOCOL_FRAME_BYTES = 65_536
internal const val MAX_TRANSFER_HISTORY = 20

internal class ProtocolFrameTooLargeException : IllegalArgumentException("Protocol frame is too large")

// Buffer complete spans instead of synchronizing once per byte. Preserve
// lookahead and an incomplete frame across socket heartbeat timeouts.
internal class ProtocolReader(private val source: InputStream) {
    private val buf = ByteArray(16 * 1024)
    private var start = 0
    private var end = 0
    private val partial = ByteArrayOutputStream(1024)

    fun readProtocolLine(maxBytes: Int): String? {
        while (true) {
            if (start == end) {
                val n = source.read(buf)
                if (n < 0) return if (partial.size() == 0) null else finish()
                start = 0
                end = n
            }
            val first = start
            while (start < end && buf[start] != 10.toByte() && buf[start] != 13.toByte()) start++
            val count = start - first
            if (partial.size() + count > maxBytes) throw ProtocolFrameTooLargeException()
            partial.write(buf, first, count)
            if (start < end && buf[start++] == 10.toByte()) return finish()
        }
    }

    private fun finish(): String = partial.toUtf8String().also { partial.reset() }
}

internal fun InputStream.readProtocolLine(maxBytes: Int = MAX_PROTOCOL_FRAME_BYTES): String? {
    val value = ByteArrayOutputStream(min(maxBytes, 1024))
    while (true) {
        when (val byte = read()) {
            -1 -> return value.takeIf { it.size() > 0 }?.toUtf8String()
            '\n'.code -> return value.toUtf8String()
            '\r'.code -> Unit
            else -> {
                if (value.size() >= maxBytes) throw ProtocolFrameTooLargeException()
                value.write(byte)
            }
        }
    }
}

private fun ByteArrayOutputStream.toUtf8String(): String = Charsets.UTF_8.newDecoder()
    .onMalformedInput(CodingErrorAction.REPORT)
    .onUnmappableCharacter(CodingErrorAction.REPORT)
    .decode(ByteBuffer.wrap(toByteArray()))
    .toString()

internal fun reconnectDelayMillis(attempt: Int): Long {
    val boundedAttempt = attempt.coerceIn(0, 30)
    return min(1L shl boundedAttempt, 30L) * 1_000L
}

internal fun heartbeatExpired(
    supported: Boolean,
    lastReceivedAtMillis: Long,
    nowMillis: Long,
    timeoutMillis: Long = 30_000L,
): Boolean = supported && nowMillis - lastReceivedAtMillis >= timeoutMillis

internal fun recoverInterruptedTransfers(
    transfers: Map<String, FileTransferState>,
): Map<String, FileTransferState> = transfers
    .mapValues { (_, transfer) ->
        if (transfer.active) transfer.copy(
            status = "Transfer interrupted — reconnect to retry",
            active = false,
            progressPercent = null,
        ) else transfer
    }
    .values
    .sortedByDescending(FileTransferState::startedAtMillis)
    .take(MAX_TRANSFER_HISTORY)
    .associateBy(FileTransferState::id)
