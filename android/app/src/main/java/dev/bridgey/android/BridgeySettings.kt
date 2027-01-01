package dev.bridgey.android

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import androidx.core.content.edit
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

enum class BridgeyFeature(val key: String, @androidx.annotation.StringRes val titleRes: Int) {
    CLIPBOARD("clipboard", R.string.clipboard),
    FILES("files", R.string.file_transfer),
    NOTIFICATIONS("notifications", R.string.notification_forwarding),
    BATTERY("battery", R.string.battery),
    FIND_DEVICE("find_device", R.string.find_device),
    PING("ping", R.string.ping),
    LINKS("links", R.string.links),
    MEDIA("media", R.string.mac_media),
    CALLS("calls", R.string.calls),
    REMOTE_INPUT("remote_input", R.string.remote_settings_title),
}

internal const val DEFAULT_REMOTE_POINTER_SPEED = 3
internal val REMOTE_POINTER_SPEEDS = 1..5
internal fun featureOnByDefault(feature: BridgeyFeature): Boolean = feature != BridgeyFeature.REMOTE_INPUT

internal fun featureEnabledByLegacyPeer(feature: BridgeyFeature): Boolean =
    feature !in setOf(BridgeyFeature.CALLS, BridgeyFeature.PING, BridgeyFeature.LINKS, BridgeyFeature.MEDIA, BridgeyFeature.REMOTE_INPUT)

// Bluetooth peers always send features.update. Never assume the LAN defaults on that route.
internal fun defaultFeatureState(bluetooth: Boolean = false): Map<BridgeyFeature, Boolean> =
    BridgeyFeature.entries.associateWith { !bluetooth && featureEnabledByLegacyPeer(it) }

private const val CALL_CONTROLS_KEY = "calls.controls"
private const val DIRECT_DIAL_KEY = "calls.dial_without_confirmation"
private const val LEGACY_CALLS_KEY = "calls.direct_enabled"

internal val callControlPermissions = arrayOf(
    Manifest.permission.READ_PHONE_STATE,
    Manifest.permission.ANSWER_PHONE_CALLS,
)

internal fun Context.hasCallControlPermissions(): Boolean =
    callControlPermissions.all { checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }

data class CallPreferences(val controls: Boolean = false, val directDial: Boolean = false) {
    internal fun canShareStatus(calls: Boolean, notifications: Boolean, granted: Boolean): Boolean =
        controls && calls && notifications && granted
}

// Before build 53 a single switch covered both actions. Never infer direct dial consent
// from that switch or from an existing Android CALL_PHONE grant.
internal fun loadCallPreferences(values: Map<String, *>): CallPreferences =
    if (values["global.calls"] == false) CallPreferences() else CallPreferences(
        controls = (values[CALL_CONTROLS_KEY] ?: values[LEGACY_CALLS_KEY]) == true,
        directDial = values[DIRECT_DIAL_KEY] == true,
    )

data class BridgeySettingsState(
    val deviceName: String,
    val globalFeatures: Map<BridgeyFeature, Boolean>,
    val deviceFeatures: Map<String, Map<BridgeyFeature, Boolean>>,
    val notificationApplications: Map<String, String>,
    val disabledNotificationPackages: Set<String>,
    val calls: CallPreferences,
    val remotePointerSpeed: Int = DEFAULT_REMOTE_POINTER_SPEED,
    val remoteVolumeKeys: Boolean = false,
)

internal fun effectiveFeatureEnabled(
    globalEnabled: Boolean,
    deviceEnabled: Boolean?,
): Boolean = globalEnabled && deviceEnabled != false

internal fun effectiveFeatureAvailable(localEnabled: Boolean, remoteEnabled: Boolean): Boolean =
    localEnabled && remoteEnabled

class BridgeySettings(context: Context, defaultDeviceName: String) {
    private val preferences = context.getSharedPreferences("bridgey.settings", Context.MODE_PRIVATE)
    private val mutableState = MutableStateFlow(load(defaultDeviceName))
    val state: StateFlow<BridgeySettingsState> = mutableState.asStateFlow()

    fun setRemotePointerSpeed(level: Int) {
        val value = level.coerceIn(REMOTE_POINTER_SPEEDS)
        preferences.edit().putInt(KEY_REMOTE_POINTER_SPEED, value).apply()
        mutableState.value = mutableState.value.copy(remotePointerSpeed = value)
    }

    fun setRemoteVolumeKeys(enabled: Boolean) {
        preferences.edit().putBoolean(KEY_REMOTE_VOLUME_KEYS, enabled).apply()
        mutableState.value = mutableState.value.copy(remoteVolumeKeys = enabled)
    }


    fun setDeviceName(value: String) {
        val name = value.trim().take(64).ifBlank { "Android device" }
        preferences.edit().putString(KEY_DEVICE_NAME, name).apply()
        mutableState.value = mutableState.value.copy(deviceName = name)
    }

    fun setGlobal(feature: BridgeyFeature, enabled: Boolean) {
        val editor = preferences.edit().putBoolean("global.${feature.key}", enabled)
        val current = mutableState.value
        val clearCalls = feature == BridgeyFeature.CALLS && !enabled
        if (clearCalls) editor.remove(CALL_CONTROLS_KEY).remove(DIRECT_DIAL_KEY)
        editor.apply()
        mutableState.value = current.copy(
            globalFeatures = current.globalFeatures + (feature to enabled),
            calls = if (clearCalls) CallPreferences() else current.calls,
        )
    }

    fun setForDevice(deviceId: String, feature: BridgeyFeature, enabled: Boolean) {
        preferences.edit().putBoolean("device.$deviceId.${feature.key}", enabled).apply()
        val current = mutableState.value.deviceFeatures[deviceId].orEmpty() + (feature to enabled)
        mutableState.value = mutableState.value.copy(
            deviceFeatures = mutableState.value.deviceFeatures + (deviceId to current),
        )
    }

    fun isEnabled(feature: BridgeyFeature, deviceId: String?): Boolean {
        val snapshot = mutableState.value
        return effectiveFeatureEnabled(
            globalEnabled = snapshot.globalFeatures[feature] != false,
            deviceEnabled = deviceId?.let { snapshot.deviceFeatures[it]?.get(feature) },
        )
    }

    @Synchronized
    fun observeNotificationApplication(packageName: String, applicationName: String) {
        val safePackage = packageName.take(256)
        val safeName = applicationName.take(128)
        if (safePackage.isBlank() || safeName.isBlank() || mutableState.value.notificationApplications[safePackage] == safeName) return
        preferences.edit().putString("$KEY_NOTIFICATION_APPLICATION_PREFIX$safePackage", safeName).apply()
        mutableState.value = mutableState.value.copy(
            notificationApplications = mutableState.value.notificationApplications + (safePackage to safeName),
        )
    }

    @Synchronized
    fun setNotificationApplicationEnabled(packageName: String, enabled: Boolean) {
        if (!mutableState.value.notificationApplications.containsKey(packageName)) return
        val disabled = if (enabled) {
            mutableState.value.disabledNotificationPackages - packageName
        } else {
            mutableState.value.disabledNotificationPackages + packageName
        }
        preferences.edit().putStringSet(KEY_DISABLED_NOTIFICATION_PACKAGES, disabled).apply()
        mutableState.value = mutableState.value.copy(disabledNotificationPackages = disabled)
    }

    @Synchronized
    fun isNotificationApplicationEnabled(packageName: String): Boolean =
        packageName !in mutableState.value.disabledNotificationPackages

    fun setCallControlsEnabled(enabled: Boolean) {
        if (enabled && !isEnabled(BridgeyFeature.CALLS, null)) return
        preferences.edit { putBoolean(CALL_CONTROLS_KEY, enabled) }
        val current = mutableState.value
        mutableState.value = current.copy(calls = current.calls.copy(controls = enabled))
    }

    fun setDirectCallsEnabled(enabled: Boolean) {
        if (enabled && !isEnabled(BridgeyFeature.CALLS, null)) return
        preferences.edit { putBoolean(DIRECT_DIAL_KEY, enabled) }
        val current = mutableState.value
        mutableState.value = current.copy(calls = current.calls.copy(directDial = enabled))
    }

    fun removeDevice(deviceId: String) {
        val editor = preferences.edit()
        BridgeyFeature.entries.forEach { editor.remove("device.$deviceId.${it.key}") }
        editor.apply()
        mutableState.value = mutableState.value.copy(deviceFeatures = mutableState.value.deviceFeatures - deviceId)
    }

    private fun load(defaultDeviceName: String): BridgeySettingsState {
        val globals = BridgeyFeature.entries.associateWith {
            preferences.getBoolean("global.${it.key}", featureOnByDefault(it))
        }
        val perDevice = mutableMapOf<String, MutableMap<BridgeyFeature, Boolean>>()
        preferences.all.forEach { (key, value) ->
            if (!key.startsWith("device.") || value !is Boolean) return@forEach
            BridgeyFeature.entries.firstOrNull { key.endsWith(".${it.key}") }?.let { feature ->
                val deviceId = key.removePrefix("device.").removeSuffix(".${feature.key}")
                if (deviceId.isNotBlank()) perDevice.getOrPut(deviceId, ::mutableMapOf)[feature] = value
            }
        }
        val notificationApplications = preferences.all.mapNotNull { (key, value) ->
            if (!key.startsWith(KEY_NOTIFICATION_APPLICATION_PREFIX) || value !is String) return@mapNotNull null
            val packageName = key.removePrefix(KEY_NOTIFICATION_APPLICATION_PREFIX)
            if (packageName.isBlank() || value.isBlank()) null else packageName to value
        }.toMap()
        val calls = loadCallPreferences(preferences.all)
        if (preferences.contains(LEGACY_CALLS_KEY)) {
            preferences.edit {
                putBoolean(CALL_CONTROLS_KEY, calls.controls)
                remove(LEGACY_CALLS_KEY)
            }
        }
        return BridgeySettingsState(
            deviceName = preferences.getString(KEY_DEVICE_NAME, null) ?: defaultDeviceName,
            globalFeatures = globals,
            remotePointerSpeed = preferences.getInt(KEY_REMOTE_POINTER_SPEED, DEFAULT_REMOTE_POINTER_SPEED)
                .takeIf { it in REMOTE_POINTER_SPEEDS } ?: DEFAULT_REMOTE_POINTER_SPEED,
            remoteVolumeKeys = preferences.getBoolean(KEY_REMOTE_VOLUME_KEYS, false),
            deviceFeatures = perDevice,
            notificationApplications = notificationApplications,
            disabledNotificationPackages = preferences.getStringSet(KEY_DISABLED_NOTIFICATION_PACKAGES, emptySet()).orEmpty(),
            calls = calls,
        )
    }

    companion object {
        private const val KEY_REMOTE_POINTER_SPEED = "remote.pointer_speed"
        private const val KEY_REMOTE_VOLUME_KEYS = "remote.volume_keys_slides"
        private const val KEY_DEVICE_NAME = "device_name"
        private const val KEY_NOTIFICATION_APPLICATION_PREFIX = "notification.application."
        private const val KEY_DISABLED_NOTIFICATION_PACKAGES = "notification.disabled_packages"
    }
}
