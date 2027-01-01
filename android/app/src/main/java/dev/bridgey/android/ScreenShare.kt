package dev.bridgey.android

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

internal enum class ScreenPhase { OFF, READY, OFFERED, INVITED, CONSENT, SENDING, VIEWING }
internal data class ScreenStatus(val phase: ScreenPhase, val token: String = "", val image: Bitmap? = null)

// Session-bound consent. No received command can start local capture.
internal class ScreenShare(private val scope: CoroutineScope) {
    private val current = MutableStateFlow(ScreenStatus(ScreenPhase.OFF))
    val state = current.asStateFlow()
    private var sid = ""
    private var send: ((Message) -> Boolean)? = null
    private var index = 0L
    private var waiting = false
    private val writes = Channel<Message>(8)

    init {
        scope.launch {
            for (msg in writes) {
                val sink = synchronized(this@ScreenShare) {
                    if (sid == msg.sessionId && (msg.kind == "screen.stop" || current.value.token == msg.transferId)) send else null
                }
                if (sink != null && !sink(msg)) stop(msg.transferId)
            }
        }
    }

    @Synchronized fun bind(id: String, sink: (Message) -> Boolean) {
        if (sid == id) return
        sid = id
        send = sink
        current.value = ScreenStatus(ScreenPhase.READY)
    }

    @Synchronized fun disconnect() {
        sid = ""
        send = null
        current.value = ScreenStatus(ScreenPhase.OFF)
    }

    private fun emit(kind: String, token: String, seq: Long? = null, block: ByteArray? = null) {
        val message = Message("screen.$kind", sid, messageId = UUID.randomUUID().toString(),
            transferId = token, sequence = seq, block = block)
        if (!writes.trySend(message).isSuccess) current.value = ScreenStatus(ScreenPhase.READY)
    }

    private fun begin(phase: ScreenPhase, token: String) {
        waiting = false
        index = 0
        current.value = ScreenStatus(phase, token)
        scope.launch {
            delay(60_000)
            synchronized(this@ScreenShare) {
                if (current.value.phase in listOf(ScreenPhase.OFFERED, ScreenPhase.INVITED, ScreenPhase.CONSENT)) stop(token)
            }
        }
    }

    @Synchronized fun request() {
        if (current.value.phase != ScreenPhase.READY) return
        val id = UUID.randomUUID().toString()
        begin(ScreenPhase.OFFERED, id)
        emit("offer", id)
    }

    @Synchronized fun view(token: String) {
        if (current.value != ScreenStatus(ScreenPhase.INVITED, token)) return
        current.value = ScreenStatus(ScreenPhase.VIEWING, token)
        emit("accept", token)
    }

    @Synchronized fun startCapture(token: String): Boolean {
        if (current.value != ScreenStatus(ScreenPhase.CONSENT, token)) return false
        current.value = ScreenStatus(ScreenPhase.SENDING, token)
        return true
    }

    @Synchronized fun frame(token: String, data: ByteArray) {
        if (current.value != ScreenStatus(ScreenPhase.SENDING, token) || waiting ||
            data.size !in 1..BlockFrame.MAX_BYTES) return
        waiting = true
        val seq = index
        emit("frame", token, seq, data)
        scope.launch {
            delay(10_000)
            synchronized(this@ScreenShare) { if (waiting && index == seq) stop(token) }
        }
    }

    @Synchronized fun stop(token: String?) {
        if (token.isNullOrEmpty() || token != current.value.token) return
        current.value = ScreenStatus(ScreenPhase.READY)
        emit("stop", token)
    }

    @Synchronized fun receive(m: Message) {
        if (m.sessionId != sid || send == null) return
        val token = m.transferId ?: return
        if (runCatching { UUID.fromString(token).toString() }.getOrNull() != token) return
        val s = current.value
        if (m.kind == "screen.offer") {
            if (s.phase == ScreenPhase.READY) begin(ScreenPhase.INVITED, token)
            else if (token != s.token) emit("stop", token)
            return
        }
        if (s.token != token) return
        when (m.kind) {
            "screen.stop" -> current.value = ScreenStatus(ScreenPhase.READY)
            "screen.accept" -> if (s.phase == ScreenPhase.OFFERED) current.value = ScreenStatus(ScreenPhase.CONSENT, token)
            "screen.ack" -> if (s.phase == ScreenPhase.SENDING && waiting && m.sequence == index) {
                index++
                waiting = false
            }
            "screen.frame" -> {
                if (s.phase != ScreenPhase.VIEWING || m.sequence != index) return
                val jpeg = m.block ?: return stop(token)
                val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size, options)
                if (options.outMimeType != "image/jpeg" || options.outWidth !in 1..1024 || options.outHeight !in 1..1024) {
                    return stop(token)
                }
                val image = BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size) ?: return stop(token)
                current.value = s.copy(image = image)
                emit("ack", token, index++)
            }
        }
    }
}
