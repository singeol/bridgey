package dev.bridgey.android

import android.app.Activity
import android.app.NotificationManager
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.widget.Toast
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
            share.state.value == ScreenStatus(ScreenPhase.CONSENT, id)) {
            val service = Intent(context, ScreenProjectionService::class.java)
                .putExtra("token", id).putExtra("grant", result.data)
            runCatching { context.startForegroundService(service) }.onFailure { share.stop(id) }
        } else share.stop(id)
    }
    val token = state.token
    when (state.phase) {
        ScreenPhase.OFF -> Unit
        ScreenPhase.READY -> OutlinedButton(onClick = share::request) { Text(stringResource(R.string.screen_share)) }
        ScreenPhase.VIEWING -> Dialog(onDismissRequest = { share.stop(token) },
            properties = DialogProperties(usePlatformDefaultWidth = false)) {
            Surface(modifier = Modifier.fillMaxSize()) {
                Column(Modifier.padding(12.dp)) {
                    Button(onClick = { share.stop(token) }) { Text(stringResource(R.string.screen_stop)) }
                    state.image?.let { Image(it.asImageBitmap(), stringResource(R.string.screen_view),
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
