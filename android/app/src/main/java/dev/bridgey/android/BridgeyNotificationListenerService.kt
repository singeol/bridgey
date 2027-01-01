package dev.bridgey.android

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.telecom.InCallService
import android.telecom.TelecomManager
import android.telephony.TelephonyCallback
import android.telephony.TelephonyManager
import android.util.Base64
import androidx.annotation.RequiresApi
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.util.UUID

class BridgeyNotificationListenerService : NotificationListenerService() {
    private val forwardedNotifications = ForwardedNotificationRegistry()
    private val storedActions = linkedMapOf<String, StoredNotificationAction>()
    private val actionTokensByNotificationId = mutableMapOf<String, List<String>>()
    private val applicationIcons = linkedMapOf<String, String>()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val pendingCallPosts = mutableMapOf<String, Runnable>()
    private val forwardedNotificationIds = mutableSetOf<String>()
    private var telephonyCallback: TelephonyCallback? = null

    private fun detachListener() {
        if (activeService?.get() === this) {
            activeService = null
            forwardedNotifications.callKeys().forEach(::retractForwardedNotification)
        }
        unregisterTelephonyCallback()
        pendingCallPosts.values.forEach(mainHandler::removeCallbacks)
        pendingCallPosts.clear()
    }

    override fun onDestroy() {
        detachListener()
        super.onDestroy()
    }

    override fun onListenerConnected() {
        super.onListenerConnected()
        activeService = java.lang.ref.WeakReference(this)
        val active = activeNotifications.orEmpty().filterNot { it.packageName == packageName }
        active.forEach {
            forwardedNotifications.record(notificationToken(it.key), it.key, it.packageName, it.notification.isLiveCall())
        }
        // Removals are not delivered while unbound, so retract anything that disappeared meanwhile.
        retractStaleForwardedNotifications(active.mapTo(mutableSetOf()) { notificationToken(it.key) })
        updateTelephonyCallback()
        refreshActiveCallNotifications()
        android.util.Log.i("Bridgey", "PLUGIN notification listener connected")
    }

    override fun onListenerDisconnected() {
        detachListener()
        super.onListenerDisconnected()
        // The system can unbind a listener (process trim, OEM battery policy) without rebinding it.
        // A revoked listener stays unbound: the platform only rebinds approved components.
        runCatching { requestRebind(ComponentName(this, javaClass)) }
            .onFailure { android.util.Log.w("Bridgey", "PLUGIN notification listener rebind request failed") }
    }

    override fun onNotificationPosted(sbn: StatusBarNotification, rankingMap: RankingMap) {
        val bridgey = application as BridgeyApplication
        if (activeService?.get() !== this || !bridgey.isPrimaryUser || !bridgey.isBridgeyEnabled || sbn.packageName == packageName) return

        // An update that is no longer forwardable retracts any earlier mirrored state for the same key.
        val notification = sbn.notification
        if (notification.flags and Notification.FLAG_GROUP_SUMMARY != 0) return retractForwardedNotification(sbn.key)
        val isCall = notification.isLiveCall()
        if (isCall && !isCallIntegrationEnabled()) return retractForwardedNotification(sbn.key)
        if (shouldIgnoreOngoingNotification(notification.flags, isCall)) {
            return retractForwardedNotification(sbn.key)
        }
        if (notification.visibility == Notification.VISIBILITY_SECRET) return retractForwardedNotification(sbn.key)

        val ranking = Ranking()
        if (rankingMap.getRanking(sbn.key, ranking) && ranking.importance <= NotificationManager.IMPORTANCE_MIN) {
            return retractForwardedNotification(sbn.key)
        }

        val title = notification.extras.getCharSequence(Notification.EXTRA_TITLE)?.toString()?.trim().orEmpty()
        val text = notification.extras.getCharSequence(Notification.EXTRA_TEXT)?.toString()?.trim().orEmpty()
        if (title.isEmpty() && text.isEmpty()) return retractForwardedNotification(sbn.key)

        val applicationName = runCatching {
            val info = packageManager.getApplicationInfo(sbn.packageName, 0)
            packageManager.getApplicationLabel(info).toString()
        }.getOrDefault(sbn.packageName)
        bridgey.settings.observeNotificationApplication(sbn.packageName, applicationName)
        if (!bridgey.settings.isNotificationApplicationEnabled(sbn.packageName)) {
            return retractForwardedNotification(sbn.key)
        }
        val applicationIcon = applicationIcon(sbn.packageName)

        val isTelephonyCall = isCall && isTelephonyCallSource(sbn.packageName)
        val telephonyCallType = if (isTelephonyCall) currentTelephonyCallType() else null
        if (telephonyCallType == "idle") {
            retractForwardedNotification(sbn.key)
            return
        }
        val notificationId = notificationToken(sbn.key)
        forwardedNotifications.record(notificationId, sbn.key, sbn.packageName, isCall)
        pendingCallPosts.remove(notificationId)?.let(mainHandler::removeCallbacks)
        val callType = if (isCall) resolvedNotificationCallType(notification, telephonyCallType, isTelephonyCall) else null
        val actions = storeActions(
            notificationId,
            notificationActionCandidates(notification, callType, isTelephonyCall && canControlSystemCalls()),
        )
        val forward = Runnable {
            pendingCallPosts.remove(notificationId)
            if (forwardedNotifications.systemKey(notificationId) != sbn.key) return@Runnable
            if (isCall && !isCallIntegrationEnabled()) return@Runnable retractForwardedNotification(sbn.key)
            bridgey.pairing.sendNotification(
                packageName = sbn.packageName,
                applicationName = applicationName,
                notificationId = notificationId,
                title = title,
                text = text,
                timestamp = sbn.postTime,
                actions = actions,
                applicationIcon = applicationIcon,
                callType = callType,
            )
            forwardedNotificationIds += notificationId
            while (forwardedNotificationIds.size > MAX_TRACKED_FORWARDED_NOTIFICATIONS) {
                forwardedNotificationIds.remove(forwardedNotificationIds.first())
            }
        }
        if (shouldDelayCallPost(callType)) {
            pendingCallPosts[notificationId] = forward
            mainHandler.postDelayed(forward, CALL_POST_SETTLE_DELAY_MS)
        } else {
            forward.run()
        }
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification) {
        super.onNotificationRemoved(sbn)
        val notificationId = forwardedNotifications.removeSystemKey(sbn.key) ?: return
        pendingCallPosts.remove(notificationId)?.let(mainHandler::removeCallbacks)
        removeActions(notificationId)
        if (!forwardedNotificationIds.remove(notificationId)) return
        val bridgey = application as BridgeyApplication
        if (!bridgey.isPrimaryUser || !bridgey.isBridgeyEnabled) return
        bridgey.pairing.sendNotificationRemoved(notificationId)
    }

    private fun dismissForwardedNotification(notificationId: String): Boolean {
        val systemKey = forwardedNotifications.systemKey(notificationId) ?: return false
        if (!canActOnNotification(notificationId)) return false
        mainHandler.post {
            if (forwardedNotifications.systemKey(notificationId) == systemKey && canActOnNotification(notificationId)) {
                cancelNotification(systemKey)
            }
        }
        return true
    }

    @Synchronized
    private fun applyApplicationFilter(packageName: String, enabled: Boolean) {
        if (enabled) return
        val bridgey = application as BridgeyApplication
        forwardedNotifications.removePackage(packageName).forEach { notificationId ->
            pendingCallPosts.remove(notificationId)?.let(mainHandler::removeCallbacks)
            removeActions(notificationId)
            if (forwardedNotificationIds.remove(notificationId) && bridgey.isPrimaryUser && bridgey.isBridgeyEnabled) {
                bridgey.pairing.sendNotificationRemoved(notificationId)
            }
        }
    }

    @Synchronized
    private fun storeActions(
        notificationId: String,
        actions: List<NotificationActionCandidate>,
    ): List<ForwardedNotificationAction> {
        removeActions(notificationId)
        val forwarded = actions.take(MAX_FORWARDED_ACTIONS).mapNotNull { action ->
            val title = action.title.trim().take(64)
            val pendingIntent = action.pendingIntent
            if (title.isEmpty()) return@mapNotNull null
            val remoteInputs = action.remoteInputs.filter(RemoteInput::getAllowFreeFormInput).toTypedArray()
            val token = newNotificationActionToken()
            storedActions[token] = StoredNotificationAction(
                notificationId = notificationId,
                pendingIntent = pendingIntent,
                remoteInputs = remoteInputs,
                systemCallAction = action.systemCallAction,
            )
            ForwardedNotificationAction(token = token, title = title, allowsReply = remoteInputs.isNotEmpty())
        }
        actionTokensByNotificationId[notificationId] = forwarded.map(ForwardedNotificationAction::token)
        while (storedActions.size > MAX_STORED_ACTIONS) storedActions.remove(storedActions.keys.first())
        return forwarded
    }

    @Synchronized
    private fun removeActions(notificationId: String) {
        actionTokensByNotificationId.remove(notificationId).orEmpty().forEach(storedActions::remove)
    }

    @Synchronized
    private fun applicationIcon(packageName: String): String? {
        applicationIcons[packageName]?.let { return it }
        val drawable = runCatching { packageManager.getApplicationIcon(packageName) }.getOrNull() ?: return null
        val encoded = ICON_SIZES.firstNotNullOfOrNull { size ->
            val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            drawable.setBounds(0, 0, size, size)
            drawable.draw(canvas)
            val bytes = ByteArrayOutputStream().use { output ->
                bitmap.compress(Bitmap.CompressFormat.PNG, 100, output)
                output.toByteArray()
            }
            bitmap.recycle()
            bytes.takeIf { it.size <= MAX_ICON_BYTES }
                ?.let { Base64.encodeToString(it, Base64.NO_WRAP) }
        } ?: return null
        applicationIcons[packageName] = encoded
        while (applicationIcons.size > MAX_CACHED_ICONS) applicationIcons.remove(applicationIcons.keys.first())
        return encoded
    }

    private fun canActOnNotification(notificationId: String): Boolean =
        activeService?.get() === this && forwardedNotifications.mayAct(notificationId, ::isCallIntegrationEnabled)

    @Synchronized
    private fun performAction(notificationId: String, actionToken: String, replyText: String?): Boolean {
        val action = storedActions[actionToken]?.takeIf { it.notificationId == notificationId } ?: return false
        if (!canActOnNotification(notificationId)) return false
        if (replyText != null && action.remoteInputs.isEmpty()) return false
        return runCatching {
            val succeeded = if (action.systemCallAction != null) {
                performSystemCallAction(action.systemCallAction)
            } else if (replyText != null && action.remoteInputs.isNotEmpty()) {
                val results = Bundle().apply {
                    action.remoteInputs.forEach { putCharSequence(it.resultKey, replyText.take(MAX_REPLY_LENGTH)) }
                }
                val fillInIntent = Intent()
                RemoteInput.addResultsToIntent(action.remoteInputs, fillInIntent, results)
                action.pendingIntent?.send(this, 0, fillInIntent)
                true
            } else {
                action.pendingIntent?.send()
                true
            }
            if (succeeded) storedActions.remove(actionToken)
            android.util.Log.i(
                "Bridgey",
                "PLUGIN notification action processed",
            )
            succeeded
        }.getOrElse {
            android.util.Log.w("Bridgey", "PLUGIN notification action failed")
            false
        }
    }

    @SuppressLint("MissingPermission")
    @Suppress("DEPRECATION")
    private fun performSystemCallAction(action: SystemCallAction): Boolean {
        if (!canControlSystemCalls()) return false
        val telecom = getSystemService(TelecomManager::class.java) ?: return false
        // Call integration requires READ_PHONE_STATE; a revoked grant must not act on an unknown call.
        val callType = currentTelephonyCallType() ?: return false
        val isInCall = runCatching { telecom.isInCall }.getOrDefault(false)
        if (!canPerformSystemCallAction(action, callType, isInCall, Build.VERSION.SDK_INT)) return false
        return when (action) {
            SystemCallAction.ANSWER -> {
                telecom.acceptRingingCall()
                true
            }
            SystemCallAction.DECLINE, SystemCallAction.HANG_UP -> Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && telecom.endCall()
        }
    }

    @Suppress("DEPRECATION")
    private fun currentTelephonyCallType(): String? {
        if (!isCallIntegrationEnabled()) return null
        if (checkSelfPermission(Manifest.permission.READ_PHONE_STATE) != PackageManager.PERMISSION_GRANTED) return null
        return runCatching { telephonyCallType(getSystemService(TelephonyManager::class.java).callState) }.getOrNull()
    }

    private fun canControlSystemCalls(): Boolean =
        isCallIntegrationEnabled() &&
            checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED &&
            checkSelfPermission(Manifest.permission.ANSWER_PHONE_CALLS) == PackageManager.PERMISSION_GRANTED

    private fun isCallIntegrationEnabled(): Boolean {
        val bridgey = application as BridgeyApplication
        return bridgey.isPrimaryUser && bridgey.isBridgeyEnabled && bridgey.pairing.canShareCallStatus()
    }

    // Phone state and Telecom controls describe the cellular call only. VoIP apps keep their own
    // CallStyle state and actions; Samsung and Xiaomi post call notifications from a separate
    // system in-call UI package rather than from the default dialer.
    private fun isTelephonyCallSource(packageName: String): Boolean {
        val telecom = runCatching { getSystemService(TelecomManager::class.java) }.getOrNull()
        val defaultDialer = runCatching { telecom?.defaultDialerPackage }.getOrNull()
        val systemDialer = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            runCatching { telecom?.systemDialerPackage }.getOrNull()
        } else {
            null
        }
        return isTelephonyCallSource(packageName, defaultDialer, systemDialer) { isSystemInCallService(packageName) }
    }

    @Suppress("DEPRECATION")
    private fun isSystemInCallService(packageName: String): Boolean = runCatching {
        val info = packageManager.getApplicationInfo(packageName, 0)
        if (info.flags and ApplicationInfo.FLAG_SYSTEM == 0) return@runCatching false
        val intent = Intent(InCallService.SERVICE_INTERFACE).setPackage(packageName)
        packageManager.queryIntentServices(intent, 0).isNotEmpty()
    }.getOrDefault(false)

    private fun updateTelephonyCallback() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        if (!isCallIntegrationEnabled()) return unregisterTelephonyCallback()
        if (telephonyCallback != null) return
        if (checkSelfPermission(Manifest.permission.READ_PHONE_STATE) != PackageManager.PERMISSION_GRANTED) return
        val callback = BridgeyCallStateCallback()
        runCatching {
            getSystemService(TelephonyManager::class.java).registerTelephonyCallback(mainExecutor, callback)
            telephonyCallback = callback
        }.onFailure { android.util.Log.w("Bridgey", "PLUGIN call-state listener registration failed") }
    }

    private fun unregisterTelephonyCallback() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return
        telephonyCallback?.let { callback ->
            runCatching { getSystemService(TelephonyManager::class.java).unregisterTelephonyCallback(callback) }
        }
        telephonyCallback = null
    }

    private fun refreshActiveCallNotifications() {
        if (!isCallIntegrationEnabled()) {
            forwardedNotifications.callKeys().forEach(::retractForwardedNotification)
            return
        }
        val ranking = currentRanking ?: return
        activeNotifications.orEmpty()
            .filter { it.packageName != packageName && it.notification.isLiveCall() }
            .forEach { onNotificationPosted(it, ranking) }
    }

    private fun removeActiveForwardedCalls() {
        activeNotifications.orEmpty()
            .filter { it.packageName != packageName && it.notification.isLiveCall() }
            .filter { isTelephonyCallSource(it.packageName) }
            .forEach { retractForwardedNotification(it.key) }
    }

    private fun retractStaleForwardedNotifications(activeNotificationIds: Set<String>) {
        val bridgey = application as BridgeyApplication
        val tracked = forwardedNotificationIds + pendingCallPosts.keys
        staleForwardedNotificationIds(tracked, activeNotificationIds).forEach { notificationId ->
            forwardedNotifications.systemKey(notificationId)?.let(forwardedNotifications::removeSystemKey)
            pendingCallPosts.remove(notificationId)?.let(mainHandler::removeCallbacks)
            removeActions(notificationId)
            if (
                forwardedNotificationIds.remove(notificationId) &&
                bridgey.isPrimaryUser && bridgey.isBridgeyEnabled
            ) {
                bridgey.pairing.sendNotificationRemoved(notificationId)
            }
        }
    }

    private fun retractForwardedNotification(systemKey: String) {
        val notificationId = forwardedNotifications.removeSystemKey(systemKey) ?: return
        pendingCallPosts.remove(notificationId)?.let(mainHandler::removeCallbacks)
        removeActions(notificationId)
        val bridgey = application as BridgeyApplication
        if (
            forwardedNotificationIds.remove(notificationId) &&
            bridgey.isPrimaryUser && bridgey.isBridgeyEnabled
        ) {
            bridgey.pairing.sendNotificationRemoved(notificationId)
        }
    }

    @RequiresApi(Build.VERSION_CODES.S)
    private inner class BridgeyCallStateCallback : TelephonyCallback(), TelephonyCallback.CallStateListener {
        override fun onCallStateChanged(state: Int) {
            when (state) {
                TelephonyManager.CALL_STATE_RINGING,
                TelephonyManager.CALL_STATE_OFFHOOK,
                -> refreshActiveCallNotifications()
                TelephonyManager.CALL_STATE_IDLE -> removeActiveForwardedCalls()
            }
        }
    }

    companion object {
        @Volatile
        private var activeService: java.lang.ref.WeakReference<BridgeyNotificationListenerService>? = null

        fun dismiss(notificationId: String): Boolean {
            val service = activeService?.get() ?: return false
            return service.dismissForwardedNotification(notificationId)
        }

        fun perform(notificationId: String, actionToken: String, replyText: String?): Boolean {
            val service = activeService?.get() ?: return false
            return service.performAction(notificationId, actionToken, replyText)
        }

        fun filterChanged(packageName: String, enabled: Boolean) {
            activeService?.get()?.applyApplicationFilter(packageName, enabled)
        }

        // Refresh on a new grant. On withdrawal discard queued posts, action tokens and visible cards.
        fun callPermissionsChanged() {
            val service = activeService?.get() ?: return
            service.mainHandler.post {
                if (activeService?.get() !== service) return@post
                service.updateTelephonyCallback()
                service.refreshActiveCallNotifications()
            }
        }

        private const val MAX_FORWARDED_ACTIONS = 4
        private const val MAX_STORED_ACTIONS = 2_048
        private const val MAX_REPLY_LENGTH = 4_096
        private const val MAX_ICON_BYTES = 20 * 1024
        private const val MAX_CACHED_ICONS = 128
        private const val MAX_TRACKED_FORWARDED_NOTIFICATIONS = 512
        private const val CALL_POST_SETTLE_DELAY_MS = 450L
        private val ICON_SIZES = listOf(64, 48, 32)
    }
}

private data class NotificationActionCandidate(
    val title: String,
    val pendingIntent: PendingIntent? = null,
    val remoteInputs: List<RemoteInput> = emptyList(),
    val systemCallAction: SystemCallAction? = null,
)

internal enum class SystemCallAction(val title: String) {
    ANSWER("Answer"), DECLINE("Decline"), HANG_UP("Hang Up"),
}

internal fun canPerformSystemCallAction(
    action: SystemCallAction,
    callType: String?,
    isInCall: Boolean,
    sdkInt: Int,
): Boolean = when (action) {
    SystemCallAction.ANSWER -> callType == "incoming"
    SystemCallAction.DECLINE -> callType == "incoming" && isInCall && sdkInt >= Build.VERSION_CODES.P
    SystemCallAction.HANG_UP -> callType == "ongoing" && isInCall && sdkInt >= Build.VERSION_CODES.P
}

private fun notificationActionCandidates(
    notification: Notification,
    callType: String?,
    canControlSystemCalls: Boolean,
): List<NotificationActionCandidate> {
    if (callType != null && canControlSystemCalls) {
        return systemCallActionCandidates(callType, Build.VERSION.SDK_INT)
    }
    val candidates = notification.actions.orEmpty().mapNotNull { action ->
        val pendingIntent = action.actionIntent ?: return@mapNotNull null
        NotificationActionCandidate(
            title = action.title?.toString().orEmpty(),
            pendingIntent = pendingIntent,
            remoteInputs = action.remoteInputs.orEmpty().toList(),
        )
    }
    if (callType == null || Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return candidates

    val callStyleCandidates = callStyleFallbackActions(callType).mapNotNull { action ->
        notification.extras.pendingIntent(action.extraKey)?.let { NotificationActionCandidate(action.title, it) }
    }
    return prioritizedCallActions(callStyleCandidates, candidates, NotificationActionCandidate::pendingIntent)
}

// CallStyle Answer, Decline and Hang Up come first so the forwarded action limit never drops them
// in favour of a dialer's own extra actions. An own action with the same intent is not repeated.
internal fun <T> prioritizedCallActions(
    callStyleActions: List<T>,
    ownActions: List<T>,
    intentOf: (T) -> Any?,
): List<T> = (callStyleActions + ownActions).distinctBy(intentOf)

private fun resolvedNotificationCallType(
    notification: Notification,
    telephonyCallType: String?,
    isTelephonyCall: Boolean,
): String {
    val reportedType = notificationCallType(notification.extras.getInt("android.callType", 0))
    if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S) return reportedType
    val hasAnswer = notification.extras.pendingIntent(Notification.EXTRA_ANSWER_INTENT) != null
    val hasDecline = notification.extras.pendingIntent(Notification.EXTRA_DECLINE_INTENT) != null
    val hasHangUp = notification.extras.pendingIntent(Notification.EXTRA_HANG_UP_INTENT) != null
    val hasFullScreenIntent = notification.fullScreenIntent != null
    val resolvedType = resolvedNotificationCallType(
        reportedType = reportedType,
        hasAnswer = hasAnswer,
        hasDecline = hasDecline,
        hasHangUp = hasHangUp,
        hasFullScreenIntent = hasFullScreenIntent,
        telephonyCallType = telephonyCallType,
        isTelephonyCall = isTelephonyCall,
    )
    return resolvedType
}

internal fun resolvedNotificationCallType(
    reportedType: String,
    hasAnswer: Boolean,
    hasDecline: Boolean,
    hasHangUp: Boolean,
    hasFullScreenIntent: Boolean = false,
    telephonyCallType: String? = null,
    isTelephonyCall: Boolean = true,
): String = when {
    telephonyCallType == "incoming" -> "incoming"
    telephonyCallType == "ongoing" -> "ongoing"
    // Samsung's dialer reports CALL_TYPE_ONGOING with only a hang-up intent while the phone is
    // still ringing. Its full-screen intent is the stable, language-independent incoming-call signal.
    // Other apps can keep a full-screen intent after answering, so a hang-up-only call stays ongoing.
    hasFullScreenIntent && (isTelephonyCall || !hasHangUp) -> "incoming"
    hasAnswer && hasDecline && !hasHangUp -> "incoming"
    hasAnswer && hasHangUp && !hasDecline -> "screening"
    hasHangUp && !hasAnswer && !hasDecline -> "ongoing"
    else -> reportedType
}

internal fun systemCallActions(callType: String, sdkInt: Int): List<SystemCallAction> = when (callType) {
    "incoming" -> buildList {
        if (sdkInt >= Build.VERSION_CODES.P) add(SystemCallAction.DECLINE)
        add(SystemCallAction.ANSWER)
    }
    "ongoing" -> if (sdkInt >= Build.VERSION_CODES.P) listOf(SystemCallAction.HANG_UP) else emptyList()
    "screening" -> buildList {
        if (sdkInt >= Build.VERSION_CODES.P) add(SystemCallAction.HANG_UP)
        add(SystemCallAction.ANSWER)
    }
    else -> emptyList()
}

private fun systemCallActionCandidates(callType: String, sdkInt: Int): List<NotificationActionCandidate> =
    systemCallActions(callType, sdkInt).map { action ->
        NotificationActionCandidate(title = action.title, systemCallAction = action)
    }

internal fun shouldDelayCallPost(callType: String?): Boolean = callType == "ongoing"

internal data class CallStyleFallbackAction(val title: String, val extraKey: String)

internal fun callStyleFallbackActions(callType: String): List<CallStyleFallbackAction> = when (callType) {
    "incoming" -> listOf(
        CallStyleFallbackAction("Decline", Notification.EXTRA_DECLINE_INTENT),
        CallStyleFallbackAction("Answer", Notification.EXTRA_ANSWER_INTENT),
    )
    "ongoing" -> listOf(CallStyleFallbackAction("Hang Up", Notification.EXTRA_HANG_UP_INTENT))
    "screening" -> listOf(
        CallStyleFallbackAction("Hang Up", Notification.EXTRA_HANG_UP_INTENT),
        CallStyleFallbackAction("Answer", Notification.EXTRA_ANSWER_INTENT),
    )
    else -> emptyList()
}

@Suppress("DEPRECATION")
private fun Bundle.pendingIntent(key: String): PendingIntent? =
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        getParcelable(key, PendingIntent::class.java)
    } else {
        getParcelable(key) as? PendingIntent
    }

data class ForwardedNotificationAction(
    val token: String,
    val title: String,
    val allowsReply: Boolean,
)

private data class StoredNotificationAction(
    val notificationId: String,
    val pendingIntent: PendingIntent?,
    val remoteInputs: Array<RemoteInput>,
    val systemCallAction: SystemCallAction?,
)

internal class ForwardedNotificationRegistry(private val limit: Int = 512) {
    private data class Entry(val systemKey: String, val packageName: String, val isCall: Boolean)
    private val entriesByNotificationId = linkedMapOf<String, Entry>()

    @Synchronized
    fun record(notificationId: String, systemKey: String, packageName: String, isCall: Boolean = false) {
        entriesByNotificationId.remove(notificationId)
        entriesByNotificationId[notificationId] = Entry(systemKey, packageName, isCall)
        while (entriesByNotificationId.size > limit) {
            entriesByNotificationId.remove(entriesByNotificationId.keys.first())
        }
    }

    @Synchronized
    fun systemKey(notificationId: String): String? = entriesByNotificationId[notificationId]?.systemKey

    @Synchronized
    fun callKeys(): List<String> = entriesByNotificationId.values.filter { it.isCall }.map { it.systemKey }

    @Synchronized
    fun mayAct(notificationId: String, callsAllowed: () -> Boolean): Boolean {
        val entry = entriesByNotificationId[notificationId] ?: return false
        return !entry.isCall || callsAllowed()
    }

    @Synchronized
    fun removeSystemKey(systemKey: String): String? {
        val notificationId = entriesByNotificationId.entries.firstOrNull { it.value.systemKey == systemKey }?.key ?: return null
        entriesByNotificationId.remove(notificationId)
        return notificationId
    }

    @Synchronized
    fun removePackage(packageName: String): List<String> {
        val notificationIds = entriesByNotificationId.filterValues { it.packageName == packageName }.keys.toList()
        notificationIds.forEach(entriesByNotificationId::remove)
        return notificationIds
    }
}

internal fun staleForwardedNotificationIds(
    trackedNotificationIds: Collection<String>,
    activeNotificationIds: Set<String>,
): List<String> = trackedNotificationIds.filterNot(activeNotificationIds::contains)

internal fun notificationToken(systemKey: String): String = MessageDigest.getInstance("SHA-256")
    .digest(systemKey.toByteArray(Charsets.UTF_8))
    .joinToString("") { "%02x".format(it.toInt() and 0xff) }

// A notification can keep its ID when Decline turns into Hang Up at the same index.
// Only the action tokens from the current notification update may be used.
internal fun newNotificationActionToken(): String = notificationToken(UUID.randomUUID().toString())

internal fun isTelephonyCallSource(
    packageName: String,
    defaultDialerPackage: String?,
    systemDialerPackage: String?,
    isSystemInCallService: () -> Boolean,
): Boolean = packageName == defaultDialerPackage || packageName == systemDialerPackage || isSystemInCallService()

// Some VoIP apps use CallStyle without setting CATEGORY_CALL. Missed calls are ordinary alerts.
private fun Notification.isLiveCall(): Boolean = isLiveCallNotification(
    category, extras.getInt("android.callType", 0), extras.getString(Notification.EXTRA_TEMPLATE),
)

internal fun isLiveCallNotification(category: String?, callType: Int, template: String?): Boolean =
    category == Notification.CATEGORY_CALL || callType != 0 || template == "android.app.Notification\$CallStyle"

internal fun shouldIgnoreOngoingNotification(flags: Int, isCall: Boolean): Boolean =
    flags and Notification.FLAG_ONGOING_EVENT != 0 && !isCall

internal fun notificationCallType(value: Int): String = when (value) {
    1 -> "incoming"
    2 -> "ongoing"
    3 -> "screening"
    else -> "unknown"
}

internal fun telephonyCallType(value: Int): String? = when (value) {
    TelephonyManager.CALL_STATE_RINGING -> "incoming"
    TelephonyManager.CALL_STATE_OFFHOOK -> "ongoing"
    TelephonyManager.CALL_STATE_IDLE -> "idle"
    else -> null
}

object NotificationAccess {
    fun isEnabled(context: Context): Boolean {
        val component = ComponentName(context, BridgeyNotificationListenerService::class.java)
        val enabled = Settings.Secure.getString(context.contentResolver, "enabled_notification_listeners")
            ?: return false
        return enabled.split(':').any { ComponentName.unflattenFromString(it) == component }
    }
}
