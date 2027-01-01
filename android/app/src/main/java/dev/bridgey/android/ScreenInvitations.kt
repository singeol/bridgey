package dev.bridgey.android

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.distinctUntilChanged

internal fun screenInviteToken(status: ScreenStatus, visible: Boolean): String? =
    status.token.takeIf { !visible && status.phase == ScreenPhase.INVITED && it.isNotEmpty() }

// A notification only brings Bridgey to the foreground. The active LAN
// invitation is checked again inside ScreenShare.view when the user accepts.
internal object ScreenInvitations {
    private const val CHANNEL = "bridgey_screen_invitations_v1"
    private const val ID = 42_511

    suspend fun observe(app: BridgeyApplication, manager: NotificationManager) {
        try {
            combine(app.pairing.screen.state, app.mainVisible, ::screenInviteToken)
                .distinctUntilChanged().collect { token ->
                    manager.cancel(ID)
                    if (token != null && screenInviteToken(app.pairing.screen.state.value, app.mainVisible.value) == token) {
                        show(app.withBridgeyLanguage(), manager)
                    }
                }
        } finally {
            manager.cancel(ID)
        }
    }

    private fun show(context: Context, manager: NotificationManager) {
        if (!manager.areNotificationsEnabled() || (Build.VERSION.SDK_INT >= 33 &&
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED)) return
        val title = context.getString(R.string.screen_invitation)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, title, NotificationManager.IMPORTANCE_HIGH))
        if (manager.getNotificationChannel(CHANNEL)?.importance == NotificationManager.IMPORTANCE_NONE) return
        val open = PendingIntent.getActivity(context, ID,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        val notification = Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_bridgey_notification)
            .setContentTitle(title)
            .setContentText(context.getString(R.string.screen_invite_open))
            .setContentIntent(open)
            .setCategory(Notification.CATEGORY_EVENT)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setAutoCancel(true)
            .setTimeoutAfter(60_000)
            .build()
        try {
            manager.notify(ID, notification)
        } catch (_: SecurityException) {
            // Permission may have changed. The in-app prompt is independent.
        }
    }
}
