package dev.bridgey.android

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.view.Surface
import java.nio.ByteBuffer
import java.util.ArrayDeque

internal object HevcCodec {
    const val MIME = MediaFormat.MIMETYPE_VIDEO_HEVC
    private fun find(encode: Boolean): String? = runCatching {
        MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.firstOrNull {
            it.isEncoder == encode && MIME in it.supportedTypes &&
                (Build.VERSION.SDK_INT < 29 || it.isHardwareAccelerated) &&
                (!encode || MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface in
                    it.getCapabilitiesForType(MIME).colorFormats)
        }?.name
    }.getOrNull()
    val decoder by lazy { find(false) }
    val encoder by lazy { if (Build.VERSION.SDK_INT >= 29) find(true) else null }
    val canDecode get() = decoder != null
    val canEncode get() = encoder != null
}

private fun ByteBuffer.readBytes(): ByteArray {
    require(remaining() in 1..VideoUnit.LIMIT)
    return ByteArray(remaining()).also { get(it) }
}

internal class ScreenEncoder(
    private val share: ScreenShare, private val token: String,
    private val width: Int, private val height: Int, private val handler: Handler,
) : MediaCodec.Callback() {
    private val codec = MediaCodec.createByCodecName(requireNotNull(HevcCodec.encoder))
    private var input: Surface? = null
    private var config = byteArrayOf()
    private var rate = 0
    @Volatile private var closed = false

    @androidx.annotation.RequiresApi(29)
    fun start(preset: VideoPreset): Surface {
        rate = preset.ceiling
        val format = MediaFormat.createVideoFormat(HevcCodec.MIME, width, height).apply {
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.HEVCProfileMain)
            setInteger(MediaFormat.KEY_BIT_RATE, rate)
            setInteger(MediaFormat.KEY_FRAME_RATE, 30)
            setFloat(MediaFormat.KEY_MAX_FPS_TO_ENCODER, 30f)
            setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
            setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
        }
        codec.setCallback(this, handler)
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val surface = codec.createInputSurface()
        input = surface
        codec.start()
        return surface
    }

    override fun onInputBufferAvailable(codec: MediaCodec, index: Int) = Unit
    override fun onError(codec: MediaCodec, e: MediaCodec.CodecException) {
        if (!closed) share.videoFailed(token)
    }
    override fun onOutputFormatChanged(codec: MediaCodec, format: MediaFormat) {
        if (closed) return
        runCatching { format.getByteBuffer("csd-0")?.duplicate()?.let { config = it.readBytes() } }
            .onFailure { share.videoFailed(token) }
    }

    override fun onOutputBufferAvailable(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
        if (closed) return
        runCatching {
            val bytes = try {
                if (info.size == 0) return@runCatching
                requireNotNull(codec.getOutputBuffer(index)).readBytes()
            } finally { codec.releaseOutputBuffer(index, false) }
            if (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG != 0) {
                config = bytes
                return@runCatching
            }
            val key = info.flags and MediaCodec.BUFFER_FLAG_KEY_FRAME != 0
            val unit = VideoUnit(width, height, if (key) config + bytes else bytes)
            val (target, sync) = share.videoFrame(token, unit, key) ?: return@runCatching
            if (rate != target || sync) codec.setParameters(Bundle().apply {
                if (rate != target) putInt(MediaCodec.PARAMETER_KEY_VIDEO_BITRATE, target)
                if (sync) putInt(MediaCodec.PARAMETER_KEY_REQUEST_SYNC_FRAME, 0)
            })
            rate = target
        }.onFailure { share.videoFailed(token) }
    }

    fun close() {
        closed = true
        handler.post {
            runCatching { codec.release() }
            input?.release()
        }
    }
}

// One worker owns the decoder and both queues. ACK only after handing a
// decoded picture to the Surface, never just for receiving a packet.
internal class ScreenDecoder(
    private val surface: Surface, private val share: ScreenShare, private val token: String,
) : MediaCodec.Callback(), VideoReceiver {
    private val worker = HandlerThread("Bridgey HEVC").apply { start() }
    private val handler = Handler(worker.looper)
    private var decoder: MediaCodec? = null
    private val free = ArrayDeque<Int>()
    private val queued = ArrayDeque<Pair<Long, ByteArray>>()
    private var width = 0
    private var height = 0
    @Volatile private var closed = false

    private fun guarded(action: () -> Unit) {
        if (!closed) runCatching(action).onFailure { share.decoderFailed(token, this) }
    }

    override fun accept(seq: Long, unit: VideoUnit) {
        handler.post {
            guarded {
                if (decoder == null) {
                    width = unit.width
                    height = unit.height
                    val format = MediaFormat.createVideoFormat(HevcCodec.MIME, width, height).apply {
                        setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, VideoUnit.LIMIT)
                        setByteBuffer("csd-0", ByteBuffer.wrap(hevcHeaders(unit.bytes)))
                    }
                    val codec = MediaCodec.createByCodecName(requireNotNull(HevcCodec.decoder))
                    decoder = codec
                    codec.setCallback(this, handler)
                    codec.configure(format, surface, null, 0)
                    codec.start()
                }
                check(width == unit.width && height == unit.height && queued.size < 4)
                queued.add(seq to unit.bytes)
                feed()
            }
        }
    }

    private fun feed() {
        val codec = decoder ?: return
        while (free.isNotEmpty() && queued.isNotEmpty()) {
            val slot = free.removeFirst()
            val (seq, bytes) = queued.removeFirst()
            requireNotNull(codec.getInputBuffer(slot)).apply { clear(); put(bytes) }
            codec.queueInputBuffer(slot, 0, bytes.size, (seq + 1) * 33333L, 0)
        }
    }

    override fun onInputBufferAvailable(codec: MediaCodec, index: Int) = guarded {
        free.add(index)
        feed()
    }

    override fun onOutputBufferAvailable(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) = guarded {
        codec.releaseOutputBuffer(index, true)
        share.rendered(token, info.presentationTimeUs / 33333L - 1)
    }

    override fun onOutputFormatChanged(codec: MediaCodec, format: MediaFormat) = guarded {
        check(format.getInteger(MediaFormat.KEY_WIDTH) in width..width + 63 &&
            format.getInteger(MediaFormat.KEY_HEIGHT) in height..height + 63)
    }

    override fun onError(codec: MediaCodec, e: MediaCodec.CodecException) {
        if (!closed) share.decoderFailed(token, this)
    }

    fun close() {
        if (closed) return
        closed = true
        handler.post {
            runCatching { decoder?.release() }
            queued.clear()
            worker.quitSafely()
        }
    }
}
