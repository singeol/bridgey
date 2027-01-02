package dev.bridgey.android

import android.app.Activity
import android.app.NotificationManager
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.media.projection.MediaProjectionConfig
import android.os.Build
import android.provider.Settings
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleResumeEffect
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.currentStateAsState
import android.widget.Toast
import android.view.SurfaceHolder
import android.view.SurfaceView
import androidx.compose.ui.Alignment
import androidx.compose.ui.viewinterop.AndroidView
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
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
internal fun ScreenControls(share: ScreenShare, peerName: String) {
    val state by share.state.collectAsState()
    when (state.phase) {
        ScreenPhase.READY -> {
            var choose by remember { mutableStateOf(false) }
            Column {
                if (state.retry) Text(stringResource(R.string.video_retry))
                FilledTonalButton(onClick = { choose = true }, modifier = Modifier.fillMaxWidth()) {
                    Text(stringResource(R.string.screen_share))
                }
            }
            if (choose) PhoneSharePicker(share, peerName, state) { choose = false }
        }
        ScreenPhase.OFFERED, ScreenPhase.SENDING, ScreenPhase.CONSENT -> Column {
            if (state.phase == ScreenPhase.SENDING) {
                Text(stringResource(if (state.control) R.string.phone_control_active else R.string.screen_sending),
                    color = MaterialTheme.colorScheme.error)
                if (state.control) Text(stringResource(R.string.phone_control_hint))
            } else {
                Text(stringResource(if (state.autoView) R.string.screen_connecting else R.string.screen_wait))
            }
            OutlinedButton(onClick = { share.stop(state.token) }, modifier = Modifier.fillMaxWidth()) {
                Text(stringResource(R.string.screen_stop))
            }
        }
        else -> Unit
    }
}

@Composable
private fun PhoneSharePicker(share: ScreenShare, peer: String, status: ScreenStatus, close: () -> Unit) {
    val context = LocalContext.current
    var preset by remember { mutableStateOf(VideoPreset.SPEED) }
    var consent by remember { mutableStateOf(false) }
    var control by remember { mutableStateOf(false) }
    val available by PhoneControlService.available.collectAsState()
    LaunchedEffect(available) { if (!available) control = false }
    if (consent) {
        AlertDialog(
            onDismissRequest = { consent = false },
            title = { Text(stringResource(R.string.phone_control_name)) },
            text = {
                Text(stringResource(R.string.phone_control_disclosure, peer), Modifier.verticalScroll(rememberScrollState()))
            },
            confirmButton = {
                Button(onClick = {
                    consent = false
                    if (available) control = true
                    else runCatching { context.startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)) }
                        .onFailure { Toast.makeText(context, R.string.phone_control_settings, Toast.LENGTH_LONG).show() }
                }) { Text(stringResource(if (available) R.string.phone_control_allow else R.string.phone_control_settings)) }
            },
            dismissButton = { TextButton(onClick = { consent = false }) { Text(stringResource(R.string.cancel)) } },
        )
        return
    }
    AlertDialog(
        onDismissRequest = close,
        title = { Text(stringResource(R.string.screen_share)) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(stringResource(R.string.screen_confirm_send, peer))
                if (status.video) {
                    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                        for (choice in VideoPreset.entries) {
                            FilterChip(selected = preset == choice, onClick = { preset = choice },
                                label = { Text(stringResource(if (choice == VideoPreset.SPEED)
                                    R.string.video_speed else R.string.video_quality)) })
                        }
                    }
                }
                if (status.touchAvailable && Build.VERSION.SDK_INT >= 34) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(stringResource(R.string.phone_control_name), Modifier.weight(1f))
                        Switch(checked = control, onCheckedChange = {
                            if (it) consent = true else control = false
                        })
                    }
                    if (control) Text(stringResource(R.string.phone_control_hint))
                }
                if (!status.autoView) Text(stringResource(R.string.screen_wait))
            }
        },
        confirmButton = {
            Button(enabled = !control || available, onClick = {
                close()
                share.request(preset, control)
            }) { Text(stringResource(R.string.screen_start)) }
        },
        dismissButton = { TextButton(onClick = close) { Text(stringResource(R.string.cancel)) } },
    )
}

@Composable
internal fun ScreenDialogs(share: ScreenShare, peerName: String) {
    val context = LocalContext.current
    val state by share.state.collectAsState()
    var pending by rememberSaveable { mutableStateOf("") }
    var launched by rememberSaveable { mutableStateOf("") }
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
    val lifecycle by LocalLifecycleOwner.current.lifecycle.currentStateAsState()
    // CONSENT is reachable only from this phone's own Start action. Never
    // relaunch the system picker on recomposition or from a background offer.
    LaunchedEffect(token, state.phase, lifecycle) {
        if (state.phase != ScreenPhase.CONSENT || lifecycle != Lifecycle.State.RESUMED ||
            launched == token || pending.isNotEmpty() || share.state.value != state) return@LaunchedEffect
        val notifications = context.getSystemService(NotificationManager::class.java)
        if (!notifications.areNotificationsEnabled() || notifications.getNotificationChannel("screen")?.importance == 0) {
            Toast.makeText(context, R.string.screen_notify, Toast.LENGTH_LONG).show()
            share.stop(token)
            return@LaunchedEffect
        }
        runCatching {
            val manager = context.getSystemService(MediaProjectionManager::class.java)
            val intent = if (state.control) {
                if (Build.VERSION.SDK_INT < 34 || PhoneControlService.current == null) error("Control unavailable")
                manager.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
            } else manager.createScreenCaptureIntent()
            pending = token
            launched = token
            launcher.launch(intent)
        }.onFailure {
            pending = ""
            share.stop(token)
        }
    }
    when (state.phase) {
        ScreenPhase.INVITED -> AlertDialog(
            onDismissRequest = { share.stop(token) },
            title = { Text(stringResource(R.string.screen_invitation)) },
            text = { Text(stringResource(R.string.screen_invite_body, peerName)) },
            confirmButton = {
                Button(onClick = { share.view(token) }) { Text(stringResource(R.string.screen_view)) }
            },
            dismissButton = {
                TextButton(onClick = { share.stop(token) }) { Text(stringResource(R.string.screen_decline)) }
            },
        )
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
                    } else {
                        LifecycleResumeEffect(share, token) {
                            share.jpegVisible(token, true)
                            onPauseOrDispose { share.jpegVisible(token, false) }
                        }
                        state.image?.let { Image(it.asImageBitmap(), stringResource(R.string.screen_view),
                            Modifier.fillMaxWidth().weight(1f)) } ?: CircularProgressIndicator()
                    }
                }
            }
        }
        else -> Unit
    }
}

@Composable
private fun VideoSurface(share: ScreenShare, token: String, ratio: Float) {
    key(token) {
        val callback = remember(share) {
            object : SurfaceHolder.Callback {
                private var decoder: ScreenDecoder? = null
                private var holder: SurfaceHolder? = null
                private var resumed = false

                // Lifecycle and Surface callbacks can arrive in either order. Some
                // devices keep the surface alive while the phone is locked.
                fun visible(value: Boolean) {
                    resumed = value
                    if (value) attach() else detach()
                }

                override fun surfaceCreated(holder: SurfaceHolder) {
                    detach()
                    this.holder = holder
                    attach()
                }

                private fun attach() {
                    val surface = holder?.surface ?: return
                    if (!resumed || !surface.isValid || decoder != null) return
                    val live = ScreenDecoder(surface, share, token)
                    decoder = live
                    share.attach(token, live)
                }

                override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) = Unit

                override fun surfaceDestroyed(holder: SurfaceHolder) {
                    if (this.holder !== holder) return
                    this.holder = null
                    detach()
                }

                private fun detach() {
                    val live = decoder ?: return
                    decoder = null
                    share.detach(token, live)
                    live.close()
                }
            }
        }
        LifecycleResumeEffect(callback) {
            callback.visible(true)
            onPauseOrDispose { callback.visible(false) }
        }
        AndroidView(factory = { context -> SurfaceView(context).apply { holder.addCallback(callback) } },
            onRelease = { view ->
                view.holder.removeCallback(callback)
                callback.surfaceDestroyed(view.holder)
            },
            modifier = Modifier.aspectRatio(ratio))
    }
}
