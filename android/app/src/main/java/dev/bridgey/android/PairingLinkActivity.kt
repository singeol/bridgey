package dev.bridgey.android

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.ui.res.stringResource
import androidx.lifecycle.compose.collectAsStateWithLifecycle

// Any app can send ACTION_VIEW. A link alone must never dial a host,
// enable a disabled service, or replace a connection.
class PairingLinkActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val app = application as BridgeyApplication
        if (!app.isPrimaryUser || intent.action != Intent.ACTION_VIEW ||
            intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        ) return finish()
        val invitation = LocalInvitation.fromCameraLink(intent.dataString)
        setContent {
            BridgeyTheme {
                val idle = app.pairing.state.collectAsStateWithLifecycle().value == PairingState.Idle
                val message = when {
                    invitation == null -> R.string.qr_failed
                    !idle -> R.string.qr_busy
                    else -> R.string.qr_link_explain
                }
                AlertDialog(
                    onDismissRequest = ::finish,
                    title = { Text(stringResource(R.string.app_name)) },
                    text = { Text(stringResource(message)) },
                    confirmButton = {
                        if (invitation != null && idle) {
                            Button(onClick = {
                                app.enableBridgey()
                                app.pairing.connectInvitation(invitation)
                                startActivity(Intent(this, MainActivity::class.java))
                                finish()
                            }) { Text(stringResource(R.string.qr_connect)) }
                        }
                    },
                    dismissButton = {
                        TextButton(onClick = ::finish) { Text(stringResource(R.string.cancel)) }
                    },
                )
            }
        }
    }
}
