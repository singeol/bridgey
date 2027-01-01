package dev.bridgey.android

import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer

internal enum class VideoPreset(val edge: Int, val ceiling: Int) {
    SPEED(960, 1_800_000), QUALITY(1600, 5_000_000)
}

// One timestamp per access unit, not per block. Never enqueue more than
// four dependent pictures. Resume at an IDR after dropping an encoded unit.
internal class VideoWindow(preset: VideoPreset) {
    private val maximum = preset.ceiling
    var bitrate = maximum
        private set
    private val pending = linkedMapOf<Long, Long>()
    private var lastChange = -1L
    private var healthy = 0
    var needsKey = true
        private set

    private fun reduce(now: Long) {
        healthy = 0
        if (lastChange < 0 || now - lastChange >= 500) {
            bitrate = maxOf(maximum / 5, bitrate * 3 / 4)
            lastChange = now
        }
    }

    fun admit(seq: Long, key: Boolean, now: Long): Boolean {
        if (pending.size >= 4) {
            needsKey = true
            reduce(now)
            return false
        }
        if (needsKey && !key) return false
        needsKey = false
        pending[seq] = now
        return true
    }

    fun waiting(seq: Long) = pending.containsKey(seq)

    fun ack(seq: Long, now: Long) {
        val elapsed = now - (pending.remove(seq) ?: return)
        when {
            elapsed >= 140 -> reduce(now)
            elapsed > 85 -> healthy = 0
            ++healthy >= 30 && now - lastChange >= 1000 -> {
                bitrate = minOf(maximum, bitrate + maximum / 10)
                lastChange = now
                healthy = 0
            }
        }
    }
}

internal data class VideoUnit(val width: Int, val height: Int, val bytes: ByteArray) {
    companion object {
        const val CAPABILITY = "screen_hevc_v1"
        const val LIMIT = 512 * 1024
        const val PART = BlockFrame.MAX_BYTES - 6
        fun validSize(w: Int, h: Int) = w in 2..1600 && h in 2..1600 && w % 2 == 0 && h % 2 == 0
    }

    fun parts(): List<ByteArray> {
        require(validSize(width, height) && bytes.size in 1..LIMIT)
        val count = (bytes.size + PART - 1) / PART
        return List(count) { i ->
            val start = i * PART
            val n = minOf(PART, bytes.size - start)
            ByteBuffer.allocate(6 + n).put(i.toByte()).put(count.toByte())
                .putShort(width.toShort()).putShort(height.toShort()).put(bytes, start, n).array()
        }
    }

    class Assembly {
        private var next = 0
        private var count = 0
        private var width = 0
        private var height = 0
        private val data = ByteArrayOutputStream()

        fun append(part: ByteArray): VideoUnit? {
            require(part.size in 7..BlockFrame.MAX_BYTES)
            val b = ByteBuffer.wrap(part)
            val i = b.get().toInt()
            val n = b.get().toInt()
            val w = b.short.toInt()
            val h = b.short.toInt()
            require(i == next && n in 1..((LIMIT + PART - 1) / PART) && i < n && validSize(w, h))
            require((i == n - 1 || b.remaining() == PART) && data.size() + b.remaining() <= LIMIT)
            if (i == 0) { count = n; width = w; height = h }
            require(n == count && width == w && height == h)
            data.write(part, 6, b.remaining())
            if (++next < count) return null
            next = 0
            return VideoUnit(w, h, data.toByteArray()).also { data.reset() }
        }
    }
}

// Mac emits VPS/SPS/PPS before the first VCL unit. Accept either start-code length.
internal fun hevcHeaders(bytes: ByteArray): ByteArray {
    var mask = 0
    var i = 0
    while (i + 4 < bytes.size && i <= 196608) {
        if (bytes[i] == 0.toByte() && bytes[i + 1] == 0.toByte() && bytes[i + 2] == 1.toByte()) {
            val start = if (i > 0 && bytes[i - 1] == 0.toByte()) i - 1 else i
            val type = (bytes[i + 3].toInt() ushr 1) and 63
            if (type in 32..34) mask = mask or (1 shl (type - 32))
            if (type < 32) {
                require(mask == 7 && type in 16..21)
                return bytes.copyOfRange(0, start)
            }
            i += 4
        } else i++
    }
    error("Missing HEVC parameter sets")
}
