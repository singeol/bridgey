package dev.bridgey.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Base64
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.VolumeProvider
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.widget.RemoteViews
import java.util.UUID

// A remote control for an existing Mac player. Audio stays on the Mac.
internal class MacMediaSession(
    private val context: Context,
    private val pairing: PairingCoordinator,
) {
    private val manager = context.getSystemService(NotificationManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private var session: MediaSession? = null
    private var volume: VolumeProvider? = null
    private var last: MacMediaState? = null
    private var cover: Bitmap? = null
    private var buttons: Notification.Builder? = null
    private var generation = ""

    private fun current(): MacMediaState? = pairing.quickActions.media.value.takeIf {
        it.hasPanelContent && !pairing.quickActions.panelHidden.value &&
            pairing.state.value is PairingState.Connected && pairing.isFeatureAvailable(BridgeyFeature.MEDIA)
    }

    private fun command(id: String, action: String, value: Int = 0) {
        if (id.isEmpty() || generation != id) return
        val state = current() ?: return
        val displayed = last ?: return
        if (action == DISMISS) {
            // This session is a remote. Removing its card must never stop audio on the Mac.
            if (state.player == displayed.player) pairing.quickActions.setPanelHidden(displayed.player, true)
            return
        }
        val operand = when (action) {
            "seek" -> value.coerceIn(0, state.duration).toString()
            "volume" -> value.coerceIn(0, 100).toString()
            else -> ""
        }
        pairing.quickActions.requestMedia(displayed, action, operand)
    }

    fun handle(intent: Intent) {
        command(intent.getStringExtra(EXTRA_ID) ?: return, intent.getStringExtra(EXTRA_ACTION) ?: return)
    }

    private fun createSession(): MediaSession {
        val id = UUID.randomUUID().toString()
        generation = id
        return MediaSession(context, "Bridgey Mac").apply {
            setSessionActivity(openApp())
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() = command(id, "play")
                override fun onPause() = command(id, "pause")
                override fun onStop() = command(id, DISMISS)
                override fun onSkipToPrevious() = command(id, "previous")
                override fun onSkipToNext() = command(id, "next")
                override fun onSeekTo(pos: Long) {
                    if (pos in 0L..604800000L) command(id, "seek", ((pos + 500L) / 1000L).toInt())
                }
            }, main)
        }
    }

    private fun remoteVolume(state: MacMediaState): VolumeProvider {
        val id = generation
        val type = if ("volume" in state.controls) VolumeProvider.VOLUME_CONTROL_ABSOLUTE else VolumeProvider.VOLUME_CONTROL_FIXED
        return object : VolumeProvider(type, 100, state.volume) {
            override fun onSetVolumeTo(volume: Int) {
                main.post {
                    if (this === this@MacMediaSession.volume) {
                        setCurrentVolume(volume.coerceIn(0, 100))
                        command(id, "volume", currentVolume)
                    }
                }
            }
            override fun onAdjustVolume(direction: Int) {
                if (direction != AudioManager.ADJUST_LOWER && direction != AudioManager.ADJUST_RAISE) return
                main.post {
                    if (this === this@MacMediaSession.volume) {
                        setCurrentVolume((currentVolume + direction * 5).coerceIn(0, 100))
                        command(id, "volume", currentVolume)
                    }
                }
            }
        }
    }

    fun update() {
        val state = current() ?: return clear()
        val prior = last
        if (prior != null && prior.player != state.player) clear()
        // MediaSession needs a real playback state to select Play or Pause.
        // A plain notification can instead show a single, stateless toggle.
        if (state.buttonsOnly) {
            if (generation.isEmpty()) generation = UUID.randomUUID().toString()
            if (prior?.player != state.player || prior.controls != state.controls) showButtons(state)
            last = state
            return
        }
        val active = session ?: createSession().also { session = it }
        val trackChanged = prior == null || !prior.sameTrack(state)
        val controlsChanged = prior?.controls != state.controls
        val metadataChanged = trackChanged || prior.artwork != state.artwork
        if (metadataChanged) {
            cover = decodeMediaCover(state.artwork)
            val metadata = MediaMetadata.Builder()
                .putString(MediaMetadata.METADATA_KEY_TITLE, state.title.ifBlank { state.player })
                .putString(MediaMetadata.METADATA_KEY_ARTIST, state.artist.ifBlank { "Bridgey · Mac" })
            if (state.duration > 0) metadata.putLong(MediaMetadata.METADATA_KEY_DURATION, state.duration * 1000L)
            cover?.let { metadata.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, it) }
            active.setMetadata(metadata.build())
        }
        if (volume == null || controlsChanged) {
            val provider = remoteVolume(state)
            volume = provider
            active.setPlaybackToRemote(provider)
        } else if (volume?.currentVolume != state.volume) {
            volume?.setCurrentVolume(state.volume)
        }
        var actions = PlaybackState.ACTION_STOP
        if ("toggle" in state.controls) {
            actions = actions or PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE
        }
        if ("previous" in state.controls) actions = actions or PlaybackState.ACTION_SKIP_TO_PREVIOUS
        if ("next" in state.controls) actions = actions or PlaybackState.ACTION_SKIP_TO_NEXT
        if (state.duration > 0 && "seek" in state.controls) actions = actions or PlaybackState.ACTION_SEEK_TO
        val now = SystemClock.elapsedRealtime()
        active.setPlaybackState(PlaybackState.Builder().setActions(actions)
            .setState(if (state.playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                state.positionMs(now), if (state.playing) 1f else 0f, now).build())
        if (!active.isActive) active.isActive = true
        if (metadataChanged || controlsChanged || prior.playing != state.playing) {
            showNotification(active, state)
        }
        last = state
    }

    private fun openApp() = PendingIntent.getActivity(context, ID,
        Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    private fun notification(): Notification.Builder {
        manager.createNotificationChannel(NotificationChannel(CHANNEL, context.getString(R.string.media_channel), NotificationManager.IMPORTANCE_LOW))
        return Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_bridgey_notification)
            .setContentIntent(openApp())
            .setDeleteIntent(pendingCommand(DISMISS, 3))
            .setCategory(Notification.CATEGORY_TRANSPORT)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setOnlyAlertOnce(true).setShowWhen(false)
    }

    private fun pendingCommand(name: String, index: Int): PendingIntent {
        val intent = Intent(context, BridgeyConnectionService::class.java).setAction(ACTION)
            .putExtra(EXTRA_ID, generation).putExtra(EXTRA_ACTION, name)
        return PendingIntent.getService(context, ID + index, intent,
            PendingIntent.FLAG_CANCEL_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    private fun showButtons(state: MacMediaState) {
        val panel = RemoteViews(context.packageName, R.layout.yandex_media_buttons)
        fun bind(id: Int, name: String, index: Int) {
            if (state.transportCommand(name) == null) {
                panel.setViewVisibility(id, android.view.View.GONE)
            } else {
                panel.setViewVisibility(id, android.view.View.VISIBLE)
                panel.setOnClickPendingIntent(id, pendingCommand(name, index))
            }
        }
        bind(R.id.media_previous, "previous", 0)
        bind(R.id.media_toggle, "toggle", 1)
        bind(R.id.media_next, "next", 2)
        buttons = notification()
            .setContentTitle(context.getString(R.string.yandex_music))
            .setStyle(Notification.DecoratedCustomViewStyle())
            .setCustomContentView(panel)
            .setCustomBigContentView(panel)
        updateButtonCaption()
    }

    // Reuse the RemoteViews and their PendingIntents while updating the caption.
    // Rebinding all three actions would cancel taps on a still-visible notification.
    fun updateButtonCaption() {
        val builder = buttons ?: return
        if (current()?.buttonsOnly != true) return
        val feedback = pairing.quickActions.mediaFeedback.value
        val caption = feedback?.let { context.getString(it.message) } ?: "Mac"
        manager.notify(ID, builder.setSubText(caption).build())
    }

    private fun showNotification(active: MediaSession, state: MacMediaState) {
        val builder = notification()
            .setContentTitle(state.title.ifBlank { state.player })
            .setContentText(state.artist.ifBlank { "Bridgey · Mac" })
            .setSubText(state.player)
            .setOngoing(state.playing)
        cover?.let { builder.setLargeIcon(it) }
        var count = 0
        fun add(name: String, icon: Int, text: String) {
            if (state.transportCommand(name) == null) return
            val pending = pendingCommand(name, count++)
            builder.addAction(Notification.Action.Builder(android.graphics.drawable.Icon.createWithResource(context, icon),
                text, pending).build())
        }
        add("previous", R.drawable.ic_media_previous, context.getString(R.string.media_previous))
        if (state.playing) add("pause", R.drawable.ic_media_pause, context.getString(R.string.media_pause))
        else add("play", R.drawable.ic_media_play, context.getString(R.string.media_play))
        add("next", R.drawable.ic_media_next, context.getString(R.string.media_next))
        builder.setStyle(Notification.MediaStyle().setMediaSession(active.sessionToken)
            .setShowActionsInCompactView(*IntArray(count) { it }))
        manager.notify(ID, builder.build())
    }

    fun clear() {
        generation = ""
        // Publish a terminal state while System UI still has the token. Release
        // alone can leave a disconnected remote looking like an active player.
        val active = session
        session = null
        active?.apply {
            setCallback(null)
            setPlaybackState(PlaybackState.Builder()
                .setActions(0L)
                .setState(PlaybackState.STATE_STOPPED, PlaybackState.PLAYBACK_POSITION_UNKNOWN, 0f)
                .build())
            isActive = false
            setMetadata(null)
        }
        volume = null
        last = null
        cover = null
        buttons = null
        manager.cancel(ID)
        active?.release()
    }

    companion object {
        const val ACTION = "dev.bridgey.android.MEDIA_CONTROL"
        private const val EXTRA_ACTION = "mediaAction"
        private const val DISMISS = "dismiss"
        private const val EXTRA_ID = "mediaSessionId"
        private const val CHANNEL = "bridgey_mac_media_v1"
        private const val ID = 42460
    }
}

// Enforce both the encoded and decoded size limits before allocating a bitmap.
internal fun decodeMediaCover(encoded: String?): Bitmap? {
    if (encoded.isNullOrEmpty() || encoded.length > 21848) return null
    return runCatching {
        val bytes = Base64.decode(encoded, Base64.DEFAULT)
        if (bytes.size > 16384) return null
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        if (bounds.outWidth !in 1..128 || bounds.outHeight !in 1..128 || bounds.outMimeType != "image/jpeg") return null
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
    }.getOrNull()
}

internal fun MacMediaState.commandFrom(displayed: MacMediaState, action: String): String? {
    if (player != displayed.player || (action == "seek" && !sameTrack(displayed))) return null
    return transportCommand(action)
}

internal fun MacMediaState.transportCommand(action: String): String? {
    if (buttonsOnly) return action.takeIf(::allowsButton)
    if (!hasTransport) return null
    return when (action) {
        "play" -> (if (explicitPlayback) "play" else "toggle").takeIf { !playing && "toggle" in controls }
        "pause" -> "pause".takeIf { playing && "toggle" in controls }
        "previous", "next", "volume" -> action.takeIf { it in controls }
        "seek" -> action.takeIf { duration > 0 && it in controls }
        else -> null
    }
}
