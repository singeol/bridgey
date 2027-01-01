package dev.bridgey.android

import android.os.SystemClock
import android.app.Application
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.UserManager
import android.provider.Settings
import dev.bridgey.core.discovery.DiscoveredPeer
import dev.bridgey.core.discovery.NsdDiscoveryService
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch

class BridgeyApplication : Application() {
    internal val mainVisible = MutableStateFlow(false)
    var isPrimaryUser: Boolean = true
        private set
    lateinit var remoteInput: RemoteInputController
        private set
    lateinit var pairing: PairingCoordinator
        private set
    lateinit var discovery: NsdDiscoveryService
        private set
    lateinit var settings: BridgeySettings
        private set
    var isBridgeyEnabled: Boolean = false
        private set
    private val applicationScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var lastBatteryIntent: Intent? = null
    private var batteryReceiverRegistered = false
    private val batteryReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            intent ?: return
            lastBatteryIntent = intent
            publishBattery(intent)
        }
    }

    private fun automaticPeers(peers: List<DiscoveredPeer>) =
        peers.filter { it.protocolVersionHint == NsdDiscoveryService.PROTOCOL_VERSION }.mapNotNull(pairing::resolveNearby)

    override fun onCreate() {
        super.onCreate()
        isPrimaryUser = getSystemService(UserManager::class.java).isSystemUser
        if (!isPrimaryUser) return
        val preferences = getSharedPreferences("bridgey", MODE_PRIVATE)
        val deviceId = preferences.getString("device_id", null) ?: UUID.randomUUID().toString().also {
            preferences.edit().putString("device_id", it).apply()
        }
        val systemDeviceName = Settings.Global.getString(contentResolver, "device_name") ?: "Android device"
        settings = BridgeySettings(this, systemDeviceName)
        val deviceName = settings.state.value.deviceName
        pairing = PairingCoordinator(this, deviceId, deviceName, settings = settings)
        startRemoteInput()
        discovery = NsdDiscoveryService(this, pairing::discoveryHint)
        applicationScope.launch {
            val lanReturn = LanReturnTracker()
            var wasTransferring = false
            combine(discovery.peers, pairing.trustedDeviceIds, pairing.state, pairing.fileTransferActive) {
                peers, trustedIds, state, transferring ->
                val justFinished = wasTransferring && !transferring
                wasTransferring = transferring
                val candidate = lanReturn.update(
                    automaticPeers(peers), (state as? PairingState.Connected)?.deviceId,
                    trustedIds, pairing.usingBluetooth, transferring,
                )
                candidate to justFinished
            }.collect { (fresh, justFinished) ->
                if (isBridgeyEnabled && pairing.state.value is PairingState.Connected) {
                    lastBatteryIntent?.let(::publishBattery)
                    if (fresh != null) {
                        // Allow the receipt or cancellation to drain before closing L2CAP.
                        if (justFinished) delay(1_000)
                        if (isBridgeyEnabled && discovery.peers.value.any { pairing.resolveNearby(it) == fresh }) {
                            pairing.returnToLan(fresh, fromRelay = false)
                        }
                    }
                }
            }
        }
        applicationScope.launch {
            combine(discovery.peers, pairing.trustedDeviceIds, pairing.state) { peers, trusted, state ->
                if (!isBridgeyEnabled || state !is PairingState.Idle) null
                else lanReconnectCandidate(automaticPeers(peers), trusted, deviceId, pairing.interruptedLan)
            }.watchIdleLan(cooldown = pairing::autoConnectDelay) { route ->
                if (isBridgeyEnabled && discovery.peers.value.any { pairing.resolveNearby(it) == route.peer }) {
                    pairing.reconnect(route)
                }
            }
        }
        applicationScope.launch {
            // Cancel retries immediately on a route, trust, transfer or address change.
            combine(discovery.peers, pairing.trustedDeviceIds, pairing.state, pairing.fileTransferActive) {
                peers, trustedIds, state, transferring ->
                val relayPeer = (state as? PairingState.Connected)?.deviceId?.takeIf { pairing.usingRelay }
                relayLanCandidate(automaticPeers(peers), relayPeer, trustedIds, transferring)
            }.watchRelayLan { candidate ->
                if (isBridgeyEnabled) pairing.returnToLan(candidate, fromRelay = true)
            }
        }
        applicationScope.launch {
            settings.state.collect { lastBatteryIntent?.let(::publishBattery) }
        }
        applicationScope.launch {
            pairing.remoteFeatures.collect { features ->
                if (features[BridgeyFeature.BATTERY] != false) lastBatteryIntent?.let(::publishBattery)
            }
        }
        if (preferences.getBoolean(PREFERENCE_ENABLED, true)) enableBridgey()
    }

    private fun startRemoteInput() {
        remoteInput = RemoteInputController(
            applicationScope,
            object : RemoteInputTransport {
                override fun connectionId() = pairing.remoteInputConnectionId()
                override fun send(connectionId: String, deviceId: String, kind: String, payload: ByteArray) =
                    pairing.sendRemoteInput(connectionId, deviceId, kind, payload)

                override fun isAvailable(deviceId: String) =
                    (pairing.state.value as? PairingState.Connected)?.deviceId == deviceId &&
                        pairing.isFeatureAvailable(BridgeyFeature.REMOTE_INPUT)
            },
            clock = SystemClock::elapsedRealtime,
        )
        pairing.remoteInputListener = remoteInput::onHostMessage
        applicationScope.launch {
            // A session ends when its Mac disconnects or either side stops allowing it.
            combine(pairing.state, pairing.remoteFeatures, settings.state) { state, _, _ -> state }.collect { state ->
                remoteInput.connectionsChanged(setOfNotNull((state as? PairingState.Connected)?.deviceId))
            }
        }
    }


    fun enableBridgey() {
        if (!isPrimaryUser) return
        getSharedPreferences("bridgey", MODE_PRIVATE).edit().putBoolean(PREFERENCE_ENABLED, true).apply()
        if (isBridgeyEnabled) return
        isBridgeyEnabled = true
        pairing.start()
        discovery.start()
        if (!batteryReceiverRegistered) {
            lastBatteryIntent = registerReceiver(batteryReceiver, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
            batteryReceiverRegistered = true
        }
        lastBatteryIntent?.let(::publishBattery)
    }

    fun disableBridgey() {
        remoteInput.stop()
        if (!isPrimaryUser) return
        getSharedPreferences("bridgey", MODE_PRIVATE).edit().putBoolean(PREFERENCE_ENABLED, false).commit()
        if (!isBridgeyEnabled) return
        isBridgeyEnabled = false
        if (batteryReceiverRegistered) {
            runCatching { unregisterReceiver(batteryReceiver) }
            batteryReceiverRegistered = false
        }
        discovery.stop()
        pairing.pause()
    }

    fun updateDeviceName(value: String) {
        settings.setDeviceName(value)
        val name = settings.state.value.deviceName
        pairing.updateDeviceName(name)
    }

    private fun publishBattery(intent: Intent) {
        val level = intent.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
        val scale = intent.getIntExtra(BatteryManager.EXTRA_SCALE, 100)
        if (level < 0 || scale <= 0) return
        val status = intent.getIntExtra(BatteryManager.EXTRA_STATUS, BatteryManager.BATTERY_STATUS_UNKNOWN)
        val percent = (level * 100 / scale).coerceIn(0, 100)
        val charging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
            status == BatteryManager.BATTERY_STATUS_FULL
        pairing.sendBattery(percent, charging)
    }

    companion object {
        private const val PREFERENCE_ENABLED = "bridgey_enabled"
    }
}
