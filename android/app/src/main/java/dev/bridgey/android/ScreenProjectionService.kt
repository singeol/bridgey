package dev.bridgey.android

import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.Image
import android.media.ImageReader
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import java.io.ByteArrayOutputStream
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

class ScreenProjectionService : Service() {
    private val share get() = (application as BridgeyApplication).pairing.screen
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private var token = ""
    private var projection: MediaProjection? = null
    private var display: VirtualDisplay? = null
    private var reader: ImageReader? = null
    private var encoder: ScreenEncoder? = null
    private var thread: HandlerThread? = null
    private val callback = object : MediaProjection.Callback() {
        override fun onStop() { stopSelf() }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    @Suppress("DEPRECATION")
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val requested = intent?.getStringExtra("token").orEmpty()
        if (intent?.action == "stop") {
            if (token.isEmpty() || token == requested) stopSelf()
            return START_NOT_STICKY
        }
        if (token.isNotEmpty()) return START_NOT_STICKY
        val grant = intent?.getParcelableExtra<Intent>("grant")
        if (grant == null || !share.startCapture(requested)) {
            stopSelf()
            return START_NOT_STICKY
        }
        token = requested
        runCatching {
            val manager = getSystemService(NotificationManager::class.java)
            val title = getString(R.string.screen_sending)
            manager.createNotificationChannel(NotificationChannel("screen", title, NotificationManager.IMPORTANCE_LOW))
            val action = Intent(this, ScreenProjectionService::class.java).setAction("stop").putExtra("token", token)
            val stop = PendingIntent.getService(this, 0, action, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            val notification = Notification.Builder(this, "screen")
                .setSmallIcon(R.drawable.ic_bridgey_notification).setContentTitle(title).setOngoing(true)
                .addAction(Notification.Action.Builder(null, getString(R.string.screen_stop), stop).build()).build()
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(42510, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION)
            } else startForeground(42510, notification)
            val media = getSystemService(MediaProjectionManager::class.java)
            val active = requireNotNull(media.getMediaProjection(Activity.RESULT_OK, grant))
            projection = active
            active.registerCallback(callback, Handler(Looper.getMainLooper()))
            val metrics = resources.displayMetrics
            val state = share.state.value
            check(state.token == token && state.phase == ScreenPhase.SENDING)
            val edge = if (state.video) state.preset.edge else 800
            val scale = minOf(1f, edge.toFloat() / maxOf(metrics.widthPixels, metrics.heightPixels))
            val alignment = if (state.video) 8 else 1
            fun scaled(px: Int) = ((px * scale).toInt() / alignment).coerceAtLeast(1) * alignment
            val w = scaled(metrics.widthPixels)
            val h = scaled(metrics.heightPixels)
            val worker = HandlerThread("Bridgey screen").apply { start() }
            thread = worker
            val surface = if (state.video && Build.VERSION.SDK_INT >= 29) {
                try {
                    val video = ScreenEncoder(share, token, w, h, Handler(worker.looper))
                    encoder = video
                    video.start(state.preset)
                } catch (e: Exception) {
                    share.videoFailed(token)
                    throw e
                }
            } else {
                check(!state.video)
                jpegSource(w, h, worker).surface
            }
            display = requireNotNull(active.createVirtualDisplay("Bridgey", w, h, metrics.densityDpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, surface, null, null))
            scope.launch {
                share.state.collect { if (it.token != token || it.phase != ScreenPhase.SENDING) stopSelf() }
            }
        }.onFailure { stopSelf() }
        return START_NOT_STICKY
    }

    private fun jpegSource(w: Int, h: Int, worker: HandlerThread): ImageReader {
        val source = ImageReader.newInstance(w, h, PixelFormat.RGBA_8888, 2)
        reader = source
        var last = 0L
        source.setOnImageAvailableListener({ images ->
            runCatching {
                images.acquireLatestImage()?.use { image ->
                    val now = SystemClock.elapsedRealtime()
                    if (now - last >= 250) {
                        last = now
                        share.frame(token, jpeg(image))
                    }
                }
            }.onFailure { stopSelf() }
        }, Handler(worker.looper))
        return source
    }

    private fun jpeg(image: Image): ByteArray {
        val plane = image.planes[0]
        val padded = Bitmap.createBitmap(plane.rowStride / plane.pixelStride, image.height, Bitmap.Config.ARGB_8888)
        try {
            padded.copyPixelsFromBuffer(plane.buffer)
            val cropped = Bitmap.createBitmap(padded, 0, 0, image.width, image.height)
            try {
                val out = ByteArrayOutputStream()
                for (quality in intArrayOf(65, 40, 20)) {
                    out.reset()
                    check(cropped.compress(Bitmap.CompressFormat.JPEG, quality, out))
                    if (out.size() <= BlockFrame.MAX_BYTES) return out.toByteArray()
                }
                return byteArrayOf()
            } finally { if (cropped !== padded) cropped.recycle() }
        } finally { padded.recycle() }
    }

    override fun onDestroy() {
        scope.cancel()
        share.stop(token)
        display?.release()
        encoder?.close()
        reader?.close()
        thread?.quitSafely()
        projection?.unregisterCallback(callback)
        projection?.stop()
        super.onDestroy()
    }
}
