package dev.bridgey.android

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.SystemClock
import java.net.URI
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONObject

internal class QuickRequestSequence {
    private val last = mutableMapOf<String, Long>()
    @Synchronized fun accept(feature: String, sequence: Long): Boolean {
        if (feature !in setOf("links", "media") || sequence !in 1..9_007_199_254_740_991L || sequence <= (last[feature] ?: 0)) return false
        last[feature] = sequence
        return true
    }
}

internal fun validatedWebLink(value: String): String? {
    val text = value.trim()
    if (text.toByteArray(Charsets.UTF_8).size > 4096 || text.any { it.isWhitespace() || it.code < 32 || it == '\\' }) return null
    val uri = runCatching { URI(text) }.getOrNull() ?: return null
    return text.takeIf { uri.scheme?.lowercase() in setOf("https", "http") &&
        !uri.host.isNullOrBlank() && uri.rawUserInfo == null && (uri.port == -1 || uri.port in 1..65535) }
}

private val transportButtons = setOf("previous", "toggle", "next")
private val playerControls = transportButtons + setOf("seek", "volume")
internal const val DEFAULT_MEDIA_HINT = "Enable a player in Mac Settings → Media"
private const val YANDEX_MUSIC = "Yandex Music"

internal fun enabledMediaControls(player: String, detail: String, controls: List<*>?): Set<String> {
    if (detail.isNotEmpty()) return emptySet()
    return when (player) {
        "Music", "Spotify" -> playerControls
        // Older Macs may still advertise sliders and stale playback data.
        YANDEX_MUSIC -> controls?.takeIf { it.size <= playerControls.size }
            ?.filterIsInstance<String>()?.intersect(transportButtons).orEmpty()
        else -> emptySet()
    }
}

data class MacMediaState(
    val player: String = "", val title: String = "", val artist: String = "",
    val playing: Boolean = false, val position: Int = 0, val duration: Int = 0, val volume: Int = 0,
    val detail: String = DEFAULT_MEDIA_HINT,
    val artwork: String? = null,
    val controls: Set<String> = emptySet(),
    val sampleMs: Long = 0,
    val explicitPlayback: Boolean = false,
) {
    val buttonsOnly: Boolean get() = player == YANDEX_MUSIC
    val playbackAction: String get() = when {
        buttonsOnly -> "toggle"
        playing -> "pause"
        else -> "play"
    }
    val hasTransport: Boolean get() = detail.isEmpty() && controls.any { it in transportButtons }

    internal fun allowsButton(action: String) = hasTransport && action in transportButtons && action in controls

    private fun supportedState(): MacMediaState = if (buttonsOnly) {
        MacMediaState(player = player, detail = detail, controls = controls.intersect(transportButtons))
    } else this

    fun sameTrack(other: MacMediaState) = player == other.player && title == other.title &&
        artist == other.artist && duration == other.duration

    // PlaybackState and the Compose card share the same monotonic time base.
    fun positionMs(nowMs: Long): Long {
        val elapsed = if (playing) (nowMs - sampleMs).coerceAtLeast(0) else 0
        return (position * 1000L + elapsed).coerceIn(0L, duration * 1000L)
    }

    fun sampledAfter(last: MacMediaState, nowMs: Long): MacMediaState {
        if (buttonsOnly) return supportedState()
        // Some desktop views repeat a cached value while their window is in the background.
        if (!playing || !last.playing || !sameTrack(last)) return copy(sampleMs = nowMs)
        if (position == last.position) return copy(sampleMs = last.sampleMs)
        // The Mac reports whole seconds. Don't rewind for a rounding difference.
        val lag = last.positionMs(nowMs) - position * 1000L
        return copy(sampleMs = if (lag in 1..999) nowMs - lag else nowMs)
    }
}

// For the three-button remote, an acknowledgement confirms only that macOS
// accepted the press. The background player may ignore it or expose old state.
internal enum class MediaFeedback(val message: Int, val caption: Int = message) {
    SENDING(R.string.media_sending),
    ACCEPTED(R.string.media_accepted),
    PRESS_ACCEPTED(R.string.yandex_press_accepted, R.string.yandex_press_caption),
    REJECTED(R.string.media_rejected, R.string.media_rejected_caption),
    TIMEOUT(R.string.media_timeout),
    OFFLINE(R.string.media_offline),
    DISABLED(R.string.media_disabled),
}

internal fun MacMediaState.commandFeedback(accepted: Boolean) = when {
    !accepted -> MediaFeedback.REJECTED
    buttonsOnly -> MediaFeedback.PRESS_ACCEPTED
    else -> MediaFeedback.ACCEPTED
}

class QuickActions(
    private val context: Context,
    private val scope: CoroutineScope,
    private val available: (BridgeyFeature) -> Boolean,
    private val send: (String, JSONObject) -> Boolean,
) {
    private val mutableLink = MutableStateFlow<String?>(null)
    val receivedLink = mutableLink.asStateFlow()
    private val mutableStatus = MutableStateFlow<String?>(null)
    val status = mutableStatus.asStateFlow()
    private val mutableMediaFeedback = MutableStateFlow<MediaFeedback?>(null)
    internal val mediaFeedback = mutableMediaFeedback.asStateFlow()
    private val mutableMedia = MutableStateFlow(MacMediaState())
    val media = mutableMedia.asStateFlow()
    private data class Pending(val id: String, val action: String, val expiry: Job)
    private val pending = mutableMapOf<String, Pending>()
    private val sliders = MediaSliders()
    private val panel = MediaPanel()
    internal val panelHidden = panel.hidden
    private var mediaExpiry: Job? = null
    private var sequence = 0L
    private val queuedSliders = linkedMapOf<String, String>()

    @Synchronized internal fun setPanelHidden(displayedPlayer: String, hidden: Boolean) {
        panel.setHidden(displayedPlayer, hidden)
    }

    private fun watchMedia(state: MacMediaState) {
        mediaExpiry?.cancel()
        val sample = panel.received(state)
        if (!state.hasTransport) return
        mediaExpiry = scope.launch {
            delay(MEDIA_SAMPLE_TIMEOUT_MS)
            synchronized(this@QuickActions) {
                if (!panel.isCurrent(sample)) return@synchronized
                clearMediaRequest()
                mutableMedia.value = MacMediaState(detail = context.getString(R.string.media_stale))
            }
        }
    }

    @Synchronized internal fun requestMedia(displayed: MacMediaState, action: String, value: String = "") {
        val current = mutableMedia.value
        val control = current.commandFrom(displayed, action) ?: return
        request(BridgeyFeature.MEDIA, control, value)
    }

    private fun request(feature: BridgeyFeature, action: String, value: String = "", queued: Boolean = false) {
        if (!available(feature)) {
            if (feature == BridgeyFeature.MEDIA) {
                clearMediaRequest()
                mutableMedia.value = MacMediaState()
                mutableMediaFeedback.value = MediaFeedback.DISABLED
            } else mutableStatus.value = context.getString(R.string.unavailable)
            return
        }
        if (feature == BridgeyFeature.MEDIA && mutableMedia.value.buttonsOnly &&
            !mutableMedia.value.allowsButton(action)) return
        val slider = feature == BridgeyFeature.MEDIA && (action == "seek" || action == "volume")
        if (slider && !queued) {
            if (!sliders.preview(action, value.toIntOrNull() ?: return, SystemClock.elapsedRealtime())) return
            mutableMedia.value = sliders.displayed
        }
        if (feature.key in pending) {
            if (slider) queuedSliders[action] = value
            return
        }
        val id = UUID.randomUUID().toString()
        val expiry = scope.launch {
            delay(8000)
            synchronized(this@QuickActions) {
                if (pending[feature.key]?.id == id) {
                    pending.remove(feature.key)
                    if (feature == BridgeyFeature.MEDIA) {
                        discardSliderRequests()
                        mutableMediaFeedback.value = MediaFeedback.TIMEOUT
                    } else mutableStatus.value = context.getString(R.string.not_confirmed)
                }
            }
        }
        pending[feature.key] = Pending(id, action, expiry)
        sequence += 1
        if (feature == BridgeyFeature.MEDIA) mutableMediaFeedback.value = MediaFeedback.SENDING
        else mutableStatus.value = context.getString(R.string.media_sending)
        val payload = JSONObject().put("version", 1).put("requestId", id)
            .put("feature", feature.key).put("action", action).put("value", value).put("sequence", sequence)
        if (feature == BridgeyFeature.MEDIA) payload.put("expectedPlayer", mutableMedia.value.player)
        if (!send("quick.request", payload)) {
            pending.remove(feature.key)?.expiry?.cancel()
            if (feature == BridgeyFeature.MEDIA) {
                discardSliderRequests()
                mutableMediaFeedback.value = MediaFeedback.OFFLINE
            } else mutableStatus.value = context.getString(R.string.not_sent)
        }
    }

    @Synchronized fun sendLink(value: String) {
        val url = validatedWebLink(value)
        if (url == null) { mutableStatus.value = context.getString(R.string.valid_url); return }
        request(BridgeyFeature.LINKS, "offer", url)
    }

    @Synchronized fun receive(kind: String, payload: JSONObject) {
        if (payload.opt("version") != 1) return
        when (kind) {
            "quick.request" -> {
                val id = payload.optString("requestId")
                if (runCatching { UUID.fromString(id) }.isFailure) return
                val link = validatedWebLink(payload.optString("value"))
                val accepted = available(BridgeyFeature.LINKS) && payload.optString("feature") == "links" &&
                    payload.optString("action") == "offer" && link != null && mutableLink.value == null
                if (accepted) mutableLink.value = link
                send("quick.result", JSONObject().put("version", 1).put("requestId", id).put("feature", "links")
                    .put("accepted", accepted))
            }
            "quick.result" -> {
                val feature = payload.optString("feature")
                val command = pending[feature] ?: return
                if (command.id != payload.optString("requestId")) return
                pending.remove(feature)
                command.expiry.cancel()
                val accepted = payload.opt("accepted") == true
                if (feature == "links") {
                    mutableStatus.value = if (accepted) context.getString(R.string.link_sent)
                        else context.getString(R.string.link_declined)
                } else if (feature == "media") {
                    mutableMediaFeedback.value = mutableMedia.value.commandFeedback(accepted)
                    if (command.action !in queuedSliders) {
                        val expire = sliders.result(command.action, accepted)
                        mutableMedia.value = sliders.displayed
                        if (expire != null) scope.launch {
                            // Allow for the Mac's follow-up sample after 650 ms.
                            delay(2000)
                            synchronized(this@QuickActions) {
                                expire()
                                mutableMedia.value = sliders.displayed
                            }
                        }
                    }
                    val next = queuedSliders.entries.firstOrNull()
                    if (next != null) {
                        val action = next.key
                        val value = queuedSliders.remove(action) ?: return
                        if (action in mutableMedia.value.controls) request(BridgeyFeature.MEDIA, action, value, queued = true)
                    }
                }
            }
            "media.state" -> {
                if (!available(BridgeyFeature.MEDIA)) return
                val position = payload.opt("position") as? Int ?: return
                val duration = payload.opt("duration") as? Int ?: return
                val volume = payload.opt("volume") as? Int ?: return
                if (position !in 0..604800 || duration !in 0..604800 || volume !in 0..100 ||
                    payload.opt("playing") !is Boolean) return
                val player = payload.optString("player").take(64)
                val detail = payload.optString("detail").take(256)
                val controls = payload.optJSONArray("controls")?.takeIf { it.length() <= playerControls.size }
                    ?.let { list -> List(list.length()) { list.opt(it) } }
                val incoming = MacMediaState(
                    player, payload.optString("title").take(256),
                    payload.optString("artist").take(256), payload.getBoolean("playing"),
                    position, duration, volume, detail,
                    (payload.opt("artwork") as? String)?.takeIf { it.length <= 21848 },
                    enabledMediaControls(player, detail, controls),
                    explicitPlayback = payload.opt("explicitPlayback") == true,
                )
                val previous = mutableMedia.value
                // A delayed response must never appear under a newly selected player.
                if (incoming.player != previous.player || !incoming.hasTransport) clearMediaRequest()
                sliders.sample(incoming, SystemClock.elapsedRealtime())
                val next = sliders.displayed
                if (!next.sameTrack(previous)) queuedSliders.clear()
                queuedSliders.keys.retainAll(next.controls)
                mutableMedia.value = next
                watchMedia(next)
            }
        }
    }

    fun openLink() {
        val link = mutableLink.value?.let(::validatedWebLink) ?: return
        if (!available(BridgeyFeature.LINKS)) { dismissLink(); return }
        runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(link)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
            .onSuccess { mutableLink.value = null }
            .onFailure { mutableStatus.value = context.getString(R.string.no_browser) }
    }
    fun dismissLink() { mutableLink.value = null }
    private fun discardSliderRequests() {
        queuedSliders.clear()
        sliders.clear()
        mutableMedia.value = sliders.displayed
    }

    private fun clearMediaRequest() {
        mediaExpiry?.cancel()
        mediaExpiry = null
        panel.reset()
        pending.remove(BridgeyFeature.MEDIA.key)?.expiry?.cancel()
        mutableMediaFeedback.value = null
        queuedSliders.clear()
        sliders.reset()
    }

    @Synchronized fun policyChanged() {
        if (!available(BridgeyFeature.LINKS)) {
            pending.remove(BridgeyFeature.LINKS.key)?.expiry?.cancel()
            mutableLink.value = null
            mutableStatus.value = null
        }
        if (!available(BridgeyFeature.MEDIA)) {
            clearMediaRequest()
            mutableMedia.value = MacMediaState()
        }
    }
    @Synchronized fun reset() {
        clearMediaRequest()
        pending.values.forEach { it.expiry.cancel() }; pending.clear()
        mutableLink.value = null; mutableMedia.value = MacMediaState(); mutableStatus.value = null
    }
}
