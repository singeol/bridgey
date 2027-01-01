package dev.bridgey.android

import android.app.Activity
import android.app.NotificationManager
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.widget.Toast
import android.view.SurfaceHolder
import android.view.SurfaceView
import androidx.compose.ui.Alignment
import androidx.compose.ui.viewinterop.AndroidView
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties

@Composable
internal fun ScreenControls(share: ScreenShare) {
    val context = LocalContext.current
    val state by share.state.collectAsState()
    var pending by rememberSaveable { mutableStateOf("") }
    val launcher = rememberLauncherForActivityResult(ActivityResultContracts.StartActivityForResult()) { result ->
        val id = pending
        pending = ""
        if (result.resultCode == Activity.RESULT_OK && result.data != null &&
            share.state.value.let { it.phase == ScreenPhase.CONSENT && it.token == id }) {
            val service = Intent(context, ScreenProjectionService::class.java)
                .putExtra("token", id).putExtra("grant", result.data)
            runCatching { context.startForegroundService(service) }.onFailure { share.stop(id) }
        } else share.stop(id)
    }
    val token = state.token
    when (state.phase) {
        ScreenPhase.OFF -> Unit
        ScreenPhase.READY -> {
            var choose by remember { mutableStateOf(false) }
            Column {
                if (state.retry) Text(stringResource(R.string.video_retry))
                OutlinedButton(onClick = { if (state.video) choose = true else share.request() }) {
                    Text(stringResource(R.string.screen_share) + if (state.video) " · H.265" else " · JPEG")
                }
                DropdownMenu(expanded = choose && state.video, onDismissRequest = { choose = false }) {
                    for (preset in VideoPreset.entries) {
                        DropdownMenuItem(text = {
                            Text(stringResource(if (preset == VideoPreset.SPEED) R.string.video_speed else R.string.video_quality))
                        }, onClick = {
                            choose = false
                            share.request(preset)
                        })
                    }
                }
            }
        }
        ScreenPhase.VIEWING -> Dialog(onDismissRequest = { share.stop(token) },
            properties = DialogProperties(usePlatformDefaultWidth = false)) {
            Surface(modifier = Modifier.fillMaxSize()) {
                Column(Modifier.padding(12.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Button(onClick = { share.stop(token) }) { Text(stringResource(R.string.screen_stop)) }
                        Text((if (state.video) "H.265" else "JPEG") + (state.fps?.let { " · $it FPS" } ?: ""))
                    }
                    if (state.video) {
                        Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
                            VideoSurface(share, token, state.ratio ?: 16f / 9f)
                        }
                    } else state.image?.let { Image(it.asImageBitmap(), stringResource(R.string.screen_view),
                        Modifier.fillMaxWidth().weight(1f)) } ?: CircularProgressIndicator()
                }
            }
        }
        else -> Column {
            when (state.phase) {
                ScreenPhase.INVITED -> Button(onClick = { share.view(token) }) { Text(stringResource(R.string.screen_view)) }
                ScreenPhase.OFFERED -> Text(stringResource(R.string.screen_wait))
                ScreenPhase.SENDING -> Text(stringResource(R.string.screen_sending), color = MaterialTheme.colorScheme.error)
                ScreenPhase.CONSENT -> Button(enabled = pending.isEmpty(), onClick = {
                    val notifications = context.getSystemService(NotificationManager::class.java)
                    if (!notifications.areNotificationsEnabled() || notifications.getNotificationChannel("screen")?.importance == 0) {
                        Toast.makeText(context, R.string.screen_notify, Toast.LENGTH_LONG).show()
                    } else {
                        pending = token
                        val manager = context.getSystemService(MediaProjectionManager::class.java)
                        launcher.launch(manager.createScreenCaptureIntent())
                    }
                }) { Text(stringResource(R.string.screen_start)) }
                else -> Unit
            }
            TextButton(onClick = { share.stop(token) }) { Text(stringResource(R.string.screen_stop)) }
        }
    }
}

@Composable
private fun VideoSurface(share: ScreenShare, token: String, ratio: Float) {
    key(token) {
        val callback = remember {
            object : SurfaceHolder.Callback {
                private var decoder: ScreenDecoder? = null
                override fun surfaceCreated(holder: SurfaceHolder) {
                    val live = ScreenDecoder(holder.surface, share, token)
                    decoder = live
                    share.attach(token, live::accept)
                }

                override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) = Unit

                override fun surfaceDestroyed(holder: SurfaceHolder) {
                    decoder?.close()
                    decoder = null
                    share.stop(token)
                }
            }
        }
        AndroidView(factory = { context -> SurfaceView(context).apply { holder.addCallback(callback) } },
            modifier = Modifier.aspectRatio(ratio))
    }
}
