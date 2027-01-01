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
internal data class ScreenStatus(val phase: ScreenPhase, val token: String = "", val image: Bitmap? = null,
    val video: Boolean = false, val preset: VideoPreset = VideoPreset.SPEED,
    val ratio: Float? = null, val retry: Boolean = false, val fps: Int? = null)

// Session-bound consent. No received command can start local capture.
internal class ScreenShare(private val scope: CoroutineScope) {
    private val current = MutableStateFlow(ScreenStatus(ScreenPhase.OFF))
    val state = current.asStateFlow()
    private var sid = ""
    private var send: ((Message) -> Boolean)? = null
    private var index = 0L
    private var waiting = false
    private val writes = Channel<Message>(48)
    private var sendVideo = false
    private var decodeVideo = false
    private var retry = false
    private var window = VideoWindow(VideoPreset.SPEED)
    private var assembly = VideoUnit.Assembly()
    private var receiver: ((Long, VideoUnit) -> Unit)? = null
    private var displayed = 0
    private val rendering = mutableSetOf<Long>()
    private fun now() = System.nanoTime() / 1_000_000L

    private fun ready() {
        receiver = null
        rendering.clear()
        assembly = VideoUnit.Assembly()
        current.value = ScreenStatus(ScreenPhase.READY, video = sendVideo && !retry, retry = retry)
    }

    init {
        scope.launch {
            for (msg in writes) {
                val sink = synchronized(this@ScreenShare) {
                    val terminal = msg.kind == "screen.stop" || msg.kind == "screen.hevc.failed"
                    if (sid == msg.sessionId && (terminal || current.value.token == msg.transferId)) send else null
                }
                if (sink != null && !sink(msg)) stop(msg.transferId)
            }
        }
    }

    fun bind(id: String, sink: (Message) -> Boolean) = bind(id, false, false, sink)

    @Synchronized fun bind(id: String, encode: Boolean, decode: Boolean, sink: (Message) -> Boolean) {
        if (sid == id) return
        sid = id
        send = sink
        sendVideo = encode
        decodeVideo = decode
        retry = false
        ready()
    }

    @Synchronized fun disconnect() {
        sid = ""
        send = null
        receiver = null
        rendering.clear()
        assembly = VideoUnit.Assembly()
        current.value = ScreenStatus(ScreenPhase.OFF)
    }

    private fun emit(kind: String, token: String, seq: Long? = null, block: ByteArray? = null) {
        val message = Message("screen.$kind", sid, messageId = UUID.randomUUID().toString(),
            transferId = token, sequence = seq, block = block)
        if (!writes.trySend(message).isSuccess) ready()
    }

    private fun begin(phase: ScreenPhase, token: String, video: Boolean, preset: VideoPreset = VideoPreset.SPEED) {
        waiting = false
        index = 0
        window = VideoWindow(preset)
        current.value = ScreenStatus(phase, token, video = video, preset = preset)
        scope.launch {
            delay(60_000)
            synchronized(this@ScreenShare) {
                if (current.value.phase in listOf(ScreenPhase.OFFERED, ScreenPhase.INVITED, ScreenPhase.CONSENT)) stop(token)
            }
        }
    }

    @Synchronized fun request(preset: VideoPreset = VideoPreset.SPEED) {
        if (current.value.phase != ScreenPhase.READY) return
        val id = UUID.randomUUID().toString()
        val video = current.value.video
        begin(ScreenPhase.OFFERED, id, video, preset)
        emit(if (video) "hevc.offer" else "offer", id)
    }

    @Synchronized fun view(token: String) {
        if (!matches(ScreenPhase.INVITED, token)) return
        current.value = current.value.copy(phase = ScreenPhase.VIEWING)
        displayed = 0
        scope.launch {
            var start = now()
            while (true) {
                delay(1_000)
                synchronized(this@ScreenShare) {
                    if (!matches(ScreenPhase.VIEWING, token)) return@launch
                    val end = now()
                    val dt = (end - start).coerceAtLeast(1)
                    current.value = current.value.copy(fps = ((displayed * 1000L + dt / 2) / dt).toInt())
                    displayed = 0
                    start = end
                }
            }
        }
        if (!current.value.video) emit("accept", token)
    }

    private fun matches(phase: ScreenPhase, token: String) = current.value.phase == phase && current.value.token == token

    @Synchronized fun attach(token: String, render: (Long, VideoUnit) -> Unit) {
        if (!matches(ScreenPhase.VIEWING, token) || !current.value.video || receiver != null) return
        receiver = render
        emit("hevc.accept", token)
    }

    @Synchronized fun rendered(token: String, seq: Long) {
        if (matches(ScreenPhase.VIEWING, token) && rendering.remove(seq)) {
            displayed++
            emit("ack", token, seq)
        }
    }

    @Synchronized fun videoFailed(token: String) {
        if (token.isEmpty() || token != current.value.token || !current.value.video) return
        retry = true
        ready()
        emit("hevc.failed", token)
    }

    @Synchronized fun videoFrame(token: String, unit: VideoUnit, key: Boolean): Pair<Int, Boolean>? {
        if (!matches(ScreenPhase.SENDING, token) || !current.value.video) return null
        val seq = index
        if (window.admit(seq, key, now())) {
            for (part in unit.parts()) emit("frame", token, seq, part)
            index++
            scope.launch {
                delay(10_000)
                synchronized(this@ScreenShare) {
                    if (matches(ScreenPhase.SENDING, token) && window.waiting(seq)) videoFailed(token)
                }
            }
        }
        return window.bitrate to window.needsKey
    }

    @Synchronized fun startCapture(token: String): Boolean {
        if (!matches(ScreenPhase.CONSENT, token)) return false
        current.value = current.value.copy(phase = ScreenPhase.SENDING)
        return true
    }

    @Synchronized fun frame(token: String, data: ByteArray) {
        if (!matches(ScreenPhase.SENDING, token) || current.value.video || waiting ||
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
        ready()
        emit("stop", token)
    }

    @Synchronized fun receive(m: Message) {
        if (m.sessionId != sid || send == null) return
        val token = m.transferId ?: return
        if (runCatching { UUID.fromString(token).toString() }.getOrNull() != token) return
        val s = current.value
        if (m.kind == "screen.offer" || m.kind == "screen.hevc.offer") {
            val video = m.kind == "screen.hevc.offer"
            if (video && !decodeVideo) emit("hevc.failed", token)
            else if (s.phase == ScreenPhase.READY) begin(ScreenPhase.INVITED, token, video)
            else if (token != s.token) emit("stop", token)
            return
        }
        if (s.token != token) return
        when (m.kind) {
            "screen.stop" -> ready()
            "screen.hevc.failed" -> if (s.video) {
                retry = true
                ready()
            }
            "screen.accept", "screen.hevc.accept" -> if (s.phase == ScreenPhase.OFFERED &&
                s.video == (m.kind == "screen.hevc.accept")) current.value = s.copy(phase = ScreenPhase.CONSENT)
            "screen.ack" -> if (s.phase == ScreenPhase.SENDING && s.video) {
                window.ack(m.sequence ?: return, now())
            } else if (s.phase == ScreenPhase.SENDING && waiting && m.sequence == index) {
                index++
                waiting = false
            }
            "screen.frame" -> {
                if (s.video && s.phase == ScreenPhase.VIEWING) {
                    val render = receiver ?: return videoFailed(token)
                    if (m.sequence != index || rendering.size >= 4) return videoFailed(token)
                    val unit = try { assembly.append(requireNotNull(m.block)) }
                        catch (_: IllegalArgumentException) { return videoFailed(token) }
                    if (unit != null) {
                        val seq = index++
                        rendering.add(seq)
                        if (s.ratio == null) current.value = s.copy(ratio = unit.width.toFloat() / unit.height)
                        render(seq, unit)
                    }
                    return
                }
                if (s.phase != ScreenPhase.VIEWING || m.sequence != index) return
                val jpeg = m.block ?: return stop(token)
                val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size, options)
                if (options.outMimeType != "image/jpeg" || options.outWidth !in 1..1024 || options.outHeight !in 1..1024) {
                    return stop(token)
                }
                val image = BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size) ?: return stop(token)
                current.value = s.copy(image = image)
                displayed++
                emit("ack", token, index++)
            }
        }
    }
}
