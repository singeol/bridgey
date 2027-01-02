package dev.bridgey.android

import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothSocket
import android.bluetooth.BluetoothSocketException
import android.content.Context
import android.content.pm.PackageManager
import androidx.annotation.RequiresApi
import dev.bridgey.core.discovery.DiscoveredPeer
import java.io.Closeable
import java.io.InputStream
import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.provider.MediaStore
import android.os.SystemClock
import android.media.AudioAttributes
import android.media.Ringtone
import android.media.RingtoneManager
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.io.BufferedWriter
import java.io.OutputStreamWriter
import java.io.OutputStream
import java.math.BigInteger
import java.net.ServerSocket
import java.net.Socket
import java.net.SocketTimeoutException
import java.security.AlgorithmParameters
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.Signature
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import javax.crypto.Mac
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.isActive
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.coroutines.ensureActive
import kotlin.coroutines.coroutineContext
import org.json.JSONObject
import org.json.JSONArray

sealed interface PairingState {
    data object Idle : PairingState
    data class Connecting(val peerName: String) : PairingState
    data class Verification(val peerName: String, val code: String, val waitingForPeer: Boolean = false) : PairingState
    data class Connected(val deviceId: String, val peerName: String) : PairingState
    data class Failed(val message: String) : PairingState
}

enum class ClipboardSendResult {
    DELIVERED,
    EMPTY,
    DISABLED,
    NOT_CONNECTED,
    CONNECTION_LOST,
    NO_ACKNOWLEDGEMENT,
    TOO_LARGE,
}

data class FileTransferState(
    val id: String,
    val name: String,
    val status: String,
    val active: Boolean,
    val progressPercent: Int?,
    val startedAtMillis: Long = System.currentTimeMillis(),
    val retryable: Boolean = false,
)

data class TrustedDevice(val id: String, val name: String)

data class RemoteBatteryStatus(val level: Int, val isCharging: Boolean)

internal fun peerFeatures(values: JSONObject): Map<BridgeyFeature, Boolean>? =
    BridgeyFeature.entries.associateWith { feature ->
        if (!values.has(feature.key) && !featureEnabledByLegacyPeer(feature)) return@associateWith false
        values.opt(feature.key) as? Boolean ?: return null
    }

class PairingCoordinator(
    context: Context,
    private val localDeviceId: String,
    localDeviceName: String,
    private val port: Int = 42_458,
    private val settings: BridgeySettings,
) {
    private val appContext = context.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    @Volatile var remoteInputListener: ((String, String, ByteArray) -> Unit)? = null
    internal val screen = ScreenShare(scope)
    val quickActions = QuickActions(appContext, scope, ::isFeatureAvailable, ::sendQuickPayload)
    private val mutableState = MutableStateFlow<PairingState>(PairingState.Idle)
    val state: StateFlow<PairingState> = mutableState.asStateFlow()
    private val identity = AndroidIdentity(context.applicationContext)
    internal fun discoveryHint(alias: String) = NearbySelection.hint(alias, localDeviceId, identity.publicKey())

    internal fun resolveNearby(peer: DiscoveredPeer): DiscoveredPeer? {
        val alias = peer.alias ?: return null
        val known = trust.trustedDevices.value.firstOrNull {
            val key = trust.identityKey(it.id) ?: return@firstOrNull false
            NearbySelection.hint(alias, it.id, key) == peer.pairingFingerprint
        }
        if (peer.protocolVersionHint == 2 && (known == null || !migration.permits(known.id, trust.identityKey(known.id)))) return null
        if (known == null && alias in trustedDeviceIds.value) return null
        return peer.copy(deviceIdHint = known?.id ?: alias, deviceNameHint = known?.name ?: "Mac · " + alias.take(4))
    }
    private val trust = AndroidTrustRegistry(context.applicationContext)
    val trustedDeviceIds: StateFlow<Set<String>> = trust.trustedDeviceIds
    val trustedDevices: StateFlow<List<TrustedDevice>> = trust.trustedDevices
    private val migration = Migration07(appContext.getSharedPreferences("bridgey.migration07", Context.MODE_PRIVATE),
        trustedDeviceIds.value.mapNotNull { id -> trust.identityKey(id)?.let { id to it } }.toMap())
    val using07: Boolean get() = session?.legacy07 == true
    @Volatile private var localDeviceName = localDeviceName
    private val mutableClipboardStatus = MutableStateFlow<String?>(null)
    val clipboardStatus: StateFlow<String?> = mutableClipboardStatus.asStateFlow()
    private val pendingClipboardSends = ConcurrentHashMap<String, (ClipboardSendResult) -> Unit>()
    private val pendingFileAccepts = ConcurrentHashMap<String, CompletableDeferred<Boolean>>()
    private val pendingFileCompletions = ConcurrentHashMap<String, CompletableDeferred<Boolean>>()
    private val mutableFileTransferStatus = MutableStateFlow<String?>(null)
    val fileTransferStatus: StateFlow<String?> = mutableFileTransferStatus.asStateFlow()
    private val mutableFileTransferActive = MutableStateFlow(false)
    val fileTransferActive: StateFlow<Boolean> = mutableFileTransferActive.asStateFlow()
    private val mutableFileTransfers = MutableStateFlow<Map<String, FileTransferState>>(emptyMap())
    val fileTransfers: StateFlow<Map<String, FileTransferState>> = mutableFileTransfers.asStateFlow()
    private val mutablePhoneRinging = MutableStateFlow(false)
    val phoneRinging: StateFlow<Boolean> = mutablePhoneRinging.asStateFlow()
    private val mutableMacRinging = MutableStateFlow(false)
    val macRinging: StateFlow<Boolean> = mutableMacRinging.asStateFlow()
    private val mutableRemoteBattery = MutableStateFlow<RemoteBatteryStatus?>(null)
    val remoteBattery: StateFlow<RemoteBatteryStatus?> = mutableRemoteBattery.asStateFlow()
    private val mutablePingStatus = MutableStateFlow<String?>(null)
    val pingStatus: StateFlow<String?> = mutablePingStatus.asStateFlow()
    private var pendingPingId: String? = null
    private val mutableRemoteFeatures = MutableStateFlow(defaultFeatureState())
    val remoteFeatures: StateFlow<Map<BridgeyFeature, Boolean>> = mutableRemoteFeatures.asStateFlow()
    private val incomingFiles = ConcurrentHashMap<String, IncomingFileTransfer>()
    private val cancelledTransferIds = ConcurrentHashMap.newKeySet<String>()
    private val outgoingFileJobs = ConcurrentHashMap<String, Job>()
    private val outgoingFileSources = ConcurrentHashMap<String, Uri>()
    val deviceId: String get() = localDeviceId
    private var server: ServerSocket? = null
    @Volatile private var session: Session? = null
        set(value) {
            if (field !== value) screen.disconnect()
            field = value
            pendingRelay.value = null
            mutableExtendedRelay.value = false
            if (value == null) BridgeyNotificationListenerService.callPermissionsChanged()
        }
    @Volatile private var acceptJob: Job? = null
    private val relayStorage = RelayStorage(appContext)
    private val configuredRelay = MutableStateFlow(relayStorage.load()?.takeIf { trust.identityKey(it.peer) != null })
    internal val relay = configuredRelay.asStateFlow()
    private val mutableExtendedRelay = MutableStateFlow(false)
    internal val extendedRelay = mutableExtendedRelay.asStateFlow()
    internal class RelayOffer(val profile: RelayProfile, val request: String, val sessionId: String)
    private val pendingRelay = MutableStateFlow<RelayOffer?>(null)
    internal val relayOffer = pendingRelay.asStateFlow()
    internal val usingRelay: Boolean get() = session?.relay != null
    internal val usingBluetooth: Boolean get() = session?.bluetooth == true
    @Volatile private var bluetoothJob: Job? = null
    @Volatile private var pendingBluetooth: BluetoothSocket? = null

    @RequiresApi(31)
    internal fun connectBluetooth() {
        if (session != null || acceptJob == null || mutableState.value != PairingState.Idle) return
        val attempt = PairingState.Connecting("Bluetooth")
        mutableState.value = attempt
        runCatching { relaySocket?.close() }
        bluetoothJob = scope.launch {
            var discovered = false
            runCatching {
                val peer = BluetoothService.find(appContext)
                ensureActive()
                if (mutableState.value !== attempt || session != null) return@launch
                if (peer == null) {
                    diagnostics.record("bluetooth", "scan", "timeout")
                    android.util.Log.i("Bridgey", "BLUETOOTH scan timeout")
                    fail(appContext.getString(R.string.bt_not_found))
                    return@launch
                }
                discovered = true
                diagnostics.record("bluetooth", "scan", "matched")
                android.util.Log.i("Bridgey", "BLUETOOTH service found")
                fun requireConnectPermission() {
                    if (appContext.checkSelfPermission(android.Manifest.permission.BLUETOOTH_CONNECT) !=
                        PackageManager.PERMISSION_GRANTED
                    ) throw SecurityException()
                }
                requireConnectPermission()
                val bonded = peer.device.bondState == BluetoothDevice.BOND_BONDED
                withBluetoothChannel(
                    isCurrent = { mutableState.value === attempt && session == null && acceptJob != null },
                    create = {
                        requireConnectPermission()
                        peer.device.createL2capChannel(peer.psm)
                    },
                    connect = { socket, remaining ->
                        ensureActive()
                        pendingBluetooth = socket
                        val deadline = scope.launch {
                            delay(remaining)
                            if (pendingBluetooth === socket) runCatching { socket.close() }
                        }
                        try {
                            requireConnectPermission()
                            ensureActive()
                            socket.connect()
                        } finally {
                            deadline.cancel()
                            if (pendingBluetooth === socket) pendingBluetooth = null
                        }
                    },
                    classify = { error ->
                        if (Build.VERSION.SDK_INT >= 34 && error is BluetoothSocketException) {
                            BluetoothChannelFailure.platform(error.errorCode)
                        } else {
                            requireConnectPermission()
                            BluetoothChannelFailure.io(
                                error, bonded && peer.device.bondState == BluetoothDevice.BOND_BONDED,
                            )
                        }
                    },
                    report = { reason, retry ->
                        val event = if (retry) "channel_retry" else "channel_error"
                        diagnostics.record("bluetooth", event, reason)
                        android.util.Log.i("Bridgey", "BLUETOOTH $event $reason")
                    },
                    now = SystemClock::elapsedRealtime,
                ) { socket ->
                    diagnostics.record("bluetooth", "channel", "opened")
                    android.util.Log.i("Bridgey", "BLUETOOTH channel opened")
                    handle(socket, initiatedLocally = true, peerHint = "Mac")
                }
            }.onFailure {
                if (isActive && session == null && mutableState.value === attempt) {
                    val stage = if (discovered) "channel" else "scan"
                    diagnostics.record("bluetooth", stage, "failed")
                    android.util.Log.i("Bridgey", "BLUETOOTH $stage failed")
                    fail(appContext.getString(if (discovered) R.string.bt_connect_failed else R.string.bt_failed))
                }
            }
        }
    }

    internal fun cancelBluetooth() {
        bluetoothJob?.cancel()
        bluetoothJob = null
        runCatching { pendingBluetooth?.close() }
        pendingBluetooth = null
        if (usingBluetooth || mutableState.value == PairingState.Connecting("Bluetooth")) dismiss()
    }

    @Volatile private var relayJob: Job? = null
    @Volatile private var relaySocket: Socket? = null

    private fun receiveRelayOffer(current: Session, message: Message) {
        if (current.relay != null || current.bluetooth || mutableState.value !is PairingState.Connected ||
            current.id != message.sessionId || current.remoteIdentityKey == null ||
            trust.identityKey(current.remoteDeviceId) != current.remoteIdentityKey
        ) return
        val request = message.messageId ?: return
        if (!current.acceptMessageId(request) || request.length != 36) return
        val data = Crypto.decrypt(current.pairingKey ?: return, message.nonce ?: return, message.ciphertext ?: return) ?: return
        val profile = RelayProfile.parse(current.remoteDeviceId, data.decodeToString()) ?: return
        val offer = RelayOffer(profile, request, current.id)
        val existing = configuredRelay.value
        if (existing != null || !pendingRelay.compareAndSet(null, offer)) {
            // Explain a stale setup only to the same trusted Mac. Never replace a profile implicitly.
            val result = if (existing?.peer == profile.peer) RelaySetupResult.ALREADY_CONFIGURED
                else RelaySetupResult.DECLINED
            sendRelayResult(current, request, result)
            return
        }
        scope.launch {
            delay(85_000)
            if (pendingRelay.compareAndSet(offer, null)) sendRelayResult(current, request, RelaySetupResult.DECLINED)
        }
    }

    private fun sendRelayResult(current: Session, request: String, result: RelaySetupResult): Boolean {
        val payload = Crypto.encrypt(current.pairingKey ?: return false, result.payload(request))
        return current.send(Message(kind = "relay.result", sessionId = current.id, messageId = request,
            nonce = payload.nonce, ciphertext = payload.ciphertext))
    }

    internal fun answerRelay(offer: RelayOffer, accept: Boolean) {
        if (!pendingRelay.compareAndSet(offer, null)) return
        scope.launch {
            val current = session ?: return@launch
            if (current.id != offer.sessionId || current.relay != null ||
                current.remoteDeviceId != offer.profile.peer || mutableState.value !is PairingState.Connected
            ) return@launch
            val saved = accept && configuredRelay.value == null && relayStorage.save(offer.profile)
            if (saved && (session !== current || trust.identityKey(offer.profile.peer) == null)) {
                relayStorage.clear()
                return@launch
            }
            val result = if (saved) RelaySetupResult.ACCEPTED else RelaySetupResult.DECLINED
            if (!sendRelayResult(current, offer.request, result)) {
                if (saved) relayStorage.clear()
            } else if (saved) {
                configuredRelay.value = offer.profile
                startRelay()
            }
        }
    }

    private fun stopRelay() {
        relayJob?.cancel()
        relayJob = null
        runCatching { relaySocket?.close() }
    }

    internal fun setExtendedRelay(profile: RelayProfile, enabled: Boolean) {
        scope.launch {
            synchronized(this@PairingCoordinator) {
                if (configuredRelay.value !== profile || profile.extended == enabled ||
                    trust.identityKey(profile.peer) == null) return@launch
                val updated = profile.withExtendedAccess(enabled)
                // Never let an existing session, transfer or pending dial inherit a changed grant.
                if (usingRelay) dismiss()
                stopRelay()
                if (relayStorage.save(updated)) {
                    configuredRelay.value = updated
                } else {
                    // Keep the pairing and base configuration even when Keystore is unavailable.
                    relayStorage.restrictToBasic()
                    configuredRelay.value = profile.withExtendedAccess(false)
                    Handler(Looper.getMainLooper()).post {
                        android.widget.Toast.makeText(appContext, R.string.relay_save_failed, android.widget.Toast.LENGTH_LONG).show()
                    }
                }
                startRelay()
            }
        }
    }

    @Synchronized
    fun removeRelay() {
        configuredRelay.value = null
        relayStorage.clear()
        if (usingRelay) dismiss()
        stopRelay()
    }

    private fun startRelay() {
        val config = configuredRelay.value ?: return
        if (acceptJob == null || relayJob != null) return
        relayJob = scope.launch {
            while (isActive && configuredRelay.value === config && trust.identityKey(config.peer) != null) {
                delay(10_000)
                if (session != null || mutableState.value != PairingState.Idle) continue
                Socket().use { raw ->
                    relaySocket = raw
                    if (!isActive || session != null || configuredRelay.value !== config) return@use
                    runCatching {
                        config.connect(raw).use { tls ->
                            if (isActive && configuredRelay.value === config && mutableState.value == PairingState.Idle) {
                                handle(tls, initiatedLocally = false, peerHint = null, relay = config)
                            }
                        }
                    }
                    if (relaySocket === raw) relaySocket = null
                }
            }
        }
    }
    private var findRingtone: Ringtone? = null
    private val diagnostics = BridgeyDiagnostics()
    private val remoteCallRequest = RemoteCallRequest(appContext)
    private var lastRemoteCallRequestAt = 0L

    init {
        scope.launch {
            settings.state.collect {
                if (!featureEnabled(BridgeyFeature.CLIPBOARD)) mutableClipboardStatus.value = null
                if (!featureEnabled(BridgeyFeature.BATTERY)) mutableRemoteBattery.value = null
                if (!featureEnabled(BridgeyFeature.PING)) clearPingStatus()
                if (!featureEnabled(BridgeyFeature.FIND_DEVICE)) {
                    stopPhoneRinging()
                    mutableMacRinging.value = false
                }
                quickActions.policyChanged()
                sendFeatureState()
            }
        }
    }

    fun start() {
        if (acceptJob != null) return
        diagnostics.record("transport", "listener_started")
        acceptJob = scope.launch {
            runCatching {
                ServerSocket(port).also { server = it }.use { listener ->
                    while (!listener.isClosed) handle(listener.accept(), initiatedLocally = false, peerHint = null)
                }
            }.onFailure { if (server?.isClosed == false) fail("Pairing listener failed") }
        }
        startRelay()
    }

    @Volatile private var automaticRetryAfter = 0L
    // A failed idle connection may predate the Wi-Fi change. Only throttle
    // the relay handoff if we actually left a working route to try LAN.
    @Volatile private var relayReturnAfter = 0L

    @Volatile internal var interruptedLan: String? = null
        private set

    internal fun autoConnectDelay(): Long =
        (automaticRetryAfter - SystemClock.elapsedRealtime()).coerceAtLeast(0L)

    internal fun reconnect(route: LanReconnect) {
        val peer = route.peer
        val id = peer.deviceIdHint ?: return
        if (autoConnectDelay() > 0 || (route.reverse && interruptedLan != id) ||
            id !in trustedDeviceIds.value || resolveNearby(peer) != peer || peer.port != port) return
        diagnostics.record("transport", "lan_retry", if (route.reverse) "reverse" else "primary")
        pair(peer.host ?: return, port, peer.deviceNameHint, returningPeer = id, automatic = true)
    }

    internal suspend fun returnToLan(candidate: DiscoveredPeer, fromRelay: Boolean) {
        val current = session ?: return
        val peer = candidate.deviceIdHint ?: return
        val host = candidate.host ?: return
        if (candidate.port != port || current.remoteDeviceId != peer ||
            !current.localConfirmed || !current.remoteConfirmed || mutableFileTransferActive.value) return
        if (fromRelay) {
            if (current.relay?.peer != peer || SystemClock.elapsedRealtime() < relayReturnAfter) return
        } else if (!current.bluetooth) return
        val pinned = trust.identityKey(peer) ?: return
        if (pinned != current.remoteIdentityKey) return
        val alias = candidate.alias ?: return
        if (candidate.pairingFingerprint != NearbySelection.hint(alias, peer, pinned)) return

        // Never sacrifice a working fallback just because a multicast record exists.
        val reachable = withContext(Dispatchers.IO) { lanListenerReachable(host, port) }
        val state = mutableState.value as? PairingState.Connected ?: return
        if (session !== current || state.deviceId != peer || trust.identityKey(peer) != pinned ||
            mutableFileTransferActive.value) return
        val route = if (fromRelay) "relay" else "bluetooth"
        diagnostics.record(route, "lan_return", if (reachable) "started" else "unreachable")
        if (!reachable) return

        // The probe carries no data. The replacement connection still has to
        // authenticate the same trusted peer before any feature is available.
        automaticRetryAfter = SystemClock.elapsedRealtime() + 30_000
        if (fromRelay) relayReturnAfter = automaticRetryAfter
        cancel()
        pair(host, port, state.peerName, returningPeer = peer)
    }

    internal fun selectNearby(peer: DiscoveredPeer, allow07: Boolean = false) {
        if (peer.protocolVersionHint == 2) {
            val id = peer.deviceIdHint ?: return
            if (!allow07 || peer.platformHint != "macos" || peer.port != 42_458 ||
                !migration.permits(id, trust.identityKey(id)) || resolveNearby(peer) != peer) return
            pair(peer.host ?: return, 42_458, peer.deviceNameHint, returningPeer = id, legacy07 = true)
            return
        }
        val host = peer.host ?: return
        pair(host, peer.port ?: 42_458, peer.deviceNameHint,
            selection = NearbySelection.fromTap(peer, trustedDeviceIds.value))
    }

    @Synchronized
    private fun pair(
        host: String, port: Int, peerName: String, returningPeer: String? = null,
        selection: NearbySelection? = null, automatic: Boolean = false, legacy07: Boolean = false,
    ) {
        if (mutableState.value != PairingState.Idle || session != null || acceptJob == null) return
        diagnostics.record("pairing", "connection_started")
        android.util.Log.i("Bridgey", "PAIRING started")
        val attempt = PairingState.Connecting(peerName)
        mutableState.value = attempt
        scope.launch {
            if (returningPeer != null && !automatic && !legacy07) delay(900)
            if (mutableState.value !== attempt) return@launch
            runCatching {
                val socket = Socket()
                try {
                    socket.connect(java.net.InetSocketAddress(host, port), 5_000)
                    socket
                } catch (error: Exception) {
                    socket.close()
                    throw error
                }
            }
                .onSuccess {
                    if (mutableState.value !== attempt) it.close()
                    else if (returningPeer != null && trust.identityKey(returningPeer) == null) {
                        it.close()
                        mutableState.compareAndSet(attempt, PairingState.Idle)
                    } else handle(it, initiatedLocally = true, peerHint = peerName, returningPeer = returningPeer,
                        selection = selection, legacy07 = legacy07)
                }
                .onFailure {
                    if (session == null && mutableState.value === attempt) {
                        if (!automatic && configuredRelay.value == null) fail("Could not connect to $peerName")
                        else {
                            automaticRetryAfter = SystemClock.elapsedRealtime() + if (automatic) 12_000 else 30_000
                            mutableState.value = PairingState.Idle
                        }
                    }
                }
        }
    }

    fun scanInvitation(value: String) {
        if (mutableState.value != PairingState.Idle || session != null || acceptJob == null) return
        val invitation = LocalInvitation.parse(value) ?: return fail(appContext.getString(R.string.qr_failed))
        connectInvitation(invitation)
    }

    @Synchronized
    internal fun connectInvitation(invitation: LocalInvitation) {
        if (session != null || acceptJob == null) return
        val error = appContext.getString(R.string.qr_failed)
        val attempt = PairingState.Connecting("Mac")
        if (!mutableState.compareAndSet(PairingState.Idle, attempt)) return
        scope.launch {
            val socket = runCatching { invitation.connect() }.getOrNull()
            if (mutableState.value !== attempt || acceptJob == null || session != null) {
                socket?.close()
            } else if (socket == null) {
                fail(error)
            } else {
                handle(socket, initiatedLocally = true, peerHint = "Mac", invitationID = invitation.id)
            }
        }
    }

    fun confirm(request: PairingState.Verification) {
        scope.launch {
            val current = session ?: return@launch
            if (mutableState.value === request && !request.waitingForPeer && current.selection == null &&
                current.pairingKey != null && !current.localConfirmed
            ) confirm(current)
        }
    }

    fun cancel() {
        interruptedLan = null
        val current = session
        session = null
        if (mutableFileTransferActive.value) cancelIncomingFiles()
        if (current != null) scope.launch {
            current.send(Message(kind = "pairing.cancel", sessionId = current.id))
            current.close()
        }
        stopPhoneRinging()
        mutableMacRinging.value = false
        mutableRemoteBattery.value = null
        clearPingStatus()
        quickActions.reset()
        mutableRemoteFeatures.value = defaultFeatureState()
        mutableState.value = PairingState.Idle
    }

    fun dismiss() {
        interruptedLan = null
        val current = session
        session = null
        if (mutableFileTransferActive.value) cancelIncomingFiles()
        current?.close()
        stopPhoneRinging()
        mutableMacRinging.value = false
        mutableRemoteBattery.value = null
        clearPingStatus()
        quickActions.reset()
        mutableRemoteFeatures.value = defaultFeatureState()
        mutableState.value = PairingState.Idle
    }

    fun forget(deviceId: String) {
        if (interruptedLan == deviceId) interruptedLan = null
        if (configuredRelay.value?.peer == deviceId) removeRelay()
        if (session?.returningPeer == deviceId || session?.remoteDeviceId == deviceId) dismiss()
        migration.retire(deviceId)
        trust.remove(deviceId)
        settings.removeDevice(deviceId)
        android.util.Log.i("Bridgey", "PAIRING revoked")
    }

    fun updateDeviceName(value: String) {
        localDeviceName = value.trim().take(64).ifBlank { "Android device" }
    }

    private fun featureEnabled(feature: BridgeyFeature, current: Session? = session): Boolean =
        (current?.legacy07 != true || feature != BridgeyFeature.REMOTE_INPUT) &&
            (current?.bluetooth != true || feature in BluetoothService.features) &&
            (current?.relay == null || current.allowsRelayFeature(feature)) &&
            settings.isEnabled(feature, current?.remoteDeviceId?.takeIf(String::isNotEmpty))

    fun isFeatureAvailable(feature: BridgeyFeature): Boolean =
        effectiveFeatureAvailable(featureEnabled(feature), mutableRemoteFeatures.value[feature] != false)

    fun remoteInputConnectionId(): String? = session?.takeIf {
        !it.legacy07 && it.relay == null && !it.bluetooth && it.pairingKey != null && mutableState.value is PairingState.Connected
    }?.id?.takeIf { it.isNotEmpty() }

    fun sendRemoteInput(connectionId: String, deviceId: String, kind: String, payload: ByteArray): Boolean {
        val current = session ?: return false
        if (current.legacy07 || current.relay != null || current.bluetooth || !kind.startsWith("input.")) return false
        if (connectionId != current.id) return false
        if (kind != "input.session.stop" && !isFeatureAvailable(BridgeyFeature.REMOTE_INPUT)) return false
        val key = current.pairingKey ?: return false
        if (mutableState.value !is PairingState.Connected || current.remoteDeviceId != deviceId) return false
        val encrypted = Crypto.encrypt(key, payload)
        return current.send(Message(kind = kind, sessionId = current.id,
            messageId = UUID.randomUUID().toString(), nonce = encrypted.nonce, ciphertext = encrypted.ciphertext))
    }

    /**
     * Remote input from the Mac: session replies and unsupported start requests arrive here. These messages skip the shared
     * message-ID window (see docs/protocol.md); the controller checks their own sequence.
     */
    private fun receiveRemoteInput(current: Session, message: Message) {
        if (current.bluetooth || current.relay != null || session !== current || mutableState.value !is PairingState.Connected || message.sessionId != current.id) return
        val key = current.pairingKey ?: return
        val nonce = message.nonce ?: return
        val ciphertext = message.ciphertext ?: return
        if (nonce.length != 16 || ciphertext.length > RemoteInputLimits.MAX_CIPHERTEXT_LENGTH) return
        val data = Crypto.decrypt(key, nonce, ciphertext) ?: return
        remoteInputListener?.invoke(current.remoteDeviceId, message.kind, data)
    }

    fun sendClipboard() {
        val clipboard = appContext.getSystemService(ClipboardManager::class.java)
        val item = clipboard.primaryClip?.takeIf { it.itemCount > 0 }?.getItemAt(0)
        val text = item?.coerceToText(appContext)?.toString()
        if (text.isNullOrEmpty()) {
            mutableClipboardStatus.value = appContext.getString(R.string.clipboard_retry)
        } else {
            sendClipboardContent(text, item.htmlText)
        }
    }

    fun sendText(text: String, onResult: (ClipboardSendResult) -> Unit = {}) =
        sendClipboardContent(text, html = null, onResult = onResult)

    private fun sendClipboardContent(
        text: String,
        html: String?,
        onResult: (ClipboardSendResult) -> Unit = {},
    ) {
        if (!isFeatureAvailable(BridgeyFeature.CLIPBOARD)) {
            mutableClipboardStatus.value = appContext.getString(R.string.clipboard_off)
            onResult(ClipboardSendResult.DISABLED)
            return
        }
        if (text.isEmpty()) {
            mutableClipboardStatus.value = appContext.getString(R.string.clipboard_empty)
            onResult(ClipboardSendResult.EMPTY)
            return
        }
        if (!clipboardTextFits(text)) {
            mutableClipboardStatus.value = appContext.getString(R.string.clipboard_big)
            onResult(ClipboardSendResult.TOO_LARGE)
            return
        }
        val connectedSession = session
        if (connectedSession == null || mutableState.value !is PairingState.Connected) {
            mutableClipboardStatus.value = appContext.getString(R.string.clipboard_offline)
            onResult(ClipboardSendResult.NOT_CONNECTED)
            return
        }
        scope.launch {
            val current = connectedSession
            if (session !== current || mutableState.value !is PairingState.Connected) {
                mutableClipboardStatus.value = appContext.getString(R.string.clipboard_offline)
                onResult(ClipboardSendResult.NOT_CONNECTED)
                return@launch
            }
            val messageId = UUID.randomUUID().toString()
            pendingClipboardSends[messageId] = onResult
            val richContent = RichClipboardContent.create(text, html)
            val plaintext = richContent?.encode() ?: text.toByteArray(Charsets.UTF_8)
            val encrypted = Crypto.encrypt(current.pairingKey!!, plaintext)
            val message = Message(
                kind = if (richContent == null) "clipboard.update" else "clipboard.rich",
                sessionId = current.id,
                messageId = messageId,
                nonce = encrypted.nonce,
                ciphertext = encrypted.ciphertext,
            )
            if (!current.send(message)) {
                pendingClipboardSends.remove(messageId)?.invoke(ClipboardSendResult.CONNECTION_LOST)
                mutableClipboardStatus.value = appContext.getString(R.string.lost)
                current.close()
                return@launch
            }
            mutableClipboardStatus.value = appContext.getString(R.string.media_sending)
            android.util.Log.i("Bridgey", "PLUGIN clipboard sent")
            delay(3_000)
            if (pendingClipboardSends.containsKey(messageId) && session === current) {
                if (!current.send(message)) {
                    pendingClipboardSends.remove(messageId)?.invoke(ClipboardSendResult.CONNECTION_LOST)
                    mutableClipboardStatus.value = appContext.getString(R.string.lost)
                    current.close()
                    return@launch
                }
                delay(3_000)
                pendingClipboardSends.remove(messageId)?.let { callback ->
                    mutableClipboardStatus.value = appContext.getString(R.string.no_ack)
                    callback(ClipboardSendResult.NO_ACKNOWLEDGEMENT)
                }
            }
        }
    }

    fun sendBattery(level: Int, isCharging: Boolean) {
        if (!isFeatureAvailable(BridgeyFeature.BATTERY)) return
        val connectedSession = session ?: return
        if (mutableState.value !is PairingState.Connected) return
        scope.launch {
            if (session !== connectedSession || mutableState.value !is PairingState.Connected) return@launch
            val payload = JSONObject()
                .put("level", level.coerceIn(0, 100))
                .put("isCharging", isCharging)
                .toString()
                .toByteArray()
            val encrypted = Crypto.encrypt(connectedSession.pairingKey!!, payload)
            if (connectedSession.send(
                    Message(
                        kind = "battery.update",
                        sessionId = connectedSession.id,
                        messageId = UUID.randomUUID().toString(),
                        nonce = encrypted.nonce,
                        ciphertext = encrypted.ciphertext,
                    ),
                )
            ) {
                android.util.Log.i("Bridgey", "PLUGIN battery sent")
            }
        }
    }

    fun sendPing() {
        val current = session
        if (current == null || mutableState.value !is PairingState.Connected) {
            mutablePingStatus.value = appContext.getString(R.string.mac_disconnected)
            return
        }
        if (!isFeatureAvailable(BridgeyFeature.PING)) {
            mutablePingStatus.value = appContext.getString(R.string.ping_version)
            return
        }
        val messageId = UUID.randomUUID().toString()
        val encrypted = Crypto.encrypt(current.pairingKey!!, JSONObject().put("version", 1).toString().toByteArray())
        pendingPingId = messageId
        mutablePingStatus.value = null
        scope.launch {
            if (session !== current || !current.send(
                    Message(
                        kind = "ping.request",
                        sessionId = current.id,
                        messageId = messageId,
                        nonce = encrypted.nonce,
                        ciphertext = encrypted.ciphertext,
                    ),
                )
            ) {
                if (pendingPingId == messageId) {
                    pendingPingId = null
                    mutablePingStatus.value = appContext.getString(R.string.ping_error)
                }
                return@launch
            }
            delay(5_000)
            if (pendingPingId == messageId) {
                pendingPingId = null
                mutablePingStatus.value = appContext.getString(R.string.ping_failed)
            }
        }
    }

    private fun receivePing(current: Session, message: Message) {
        if (!featureEnabled(BridgeyFeature.PING, current)) {
            sendFeatureState()
            return
        }
        if (mutableState.value !is PairingState.Connected || message.sessionId != current.id) return
        val messageId = message.messageId ?: return
        if (!current.acceptMessageId(messageId)) return
        val plaintext = Crypto.decrypt(
            current.pairingKey!!,
            message.nonce ?: return fail("Invalid encrypted ping"),
            message.ciphertext ?: return fail("Invalid encrypted ping"),
        ) ?: return fail("Invalid encrypted ping")
        if (runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)).getInt("version") }.getOrNull() != 1) {
            return fail("Invalid ping")
        }
        Handler(Looper.getMainLooper()).post {
            android.widget.Toast.makeText(appContext, "Ping from ${current.peerName}", android.widget.Toast.LENGTH_SHORT).show()
            RingtoneManager.getRingtone(appContext, RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION))?.play()
        }
        current.send(Message(kind = "ping.ack", sessionId = current.id, messageId = messageId))
        android.util.Log.i("Bridgey", "PLUGIN ping received")
    }

    private fun clearPingStatus() {
        pendingPingId = null
        mutablePingStatus.value = null
    }

    private fun sendQuickPayload(kind: String, payload: JSONObject): Boolean {
        val current = session ?: return false
        val key = current.pairingKey ?: return false
        if (mutableState.value !is PairingState.Connected) return false
        val encrypted = Crypto.encrypt(key, payload.toString().toByteArray(Charsets.UTF_8))
        scope.launch {
            if (session === current) current.send(Message(kind = kind, sessionId = current.id,
                messageId = UUID.randomUUID().toString(), nonce = encrypted.nonce, ciphertext = encrypted.ciphertext))
        }
        return true
    }

    private fun receiveQuickPayload(current: Session, message: Message) {
        if (session !== current || mutableState.value !is PairingState.Connected || message.sessionId != current.id) return
        val key = current.pairingKey ?: return
        val id = message.messageId ?: return
        if (!current.acceptMessageId(id)) return
        val data = Crypto.decrypt(key, message.nonce ?: return, message.ciphertext ?: return) ?: return
        if (data.size > if (message.kind == "media.state") 32768 else 8192) return
        val payload = runCatching { JSONObject(data.toString(Charsets.UTF_8)) }.getOrNull() ?: return
        if (message.kind == "quick.request") {
            val raw = payload.opt("sequence")
            if (raw !is Int && raw !is Long) return
            val sequence = (raw as Number).toLong()
            if (!current.quickSequence.accept(payload.optString("feature"), sequence)) return
        }
        quickActions.receive(message.kind, payload)
    }

    private fun offersCallStatus(current: Session): Boolean = settings.state.value.calls.canShareStatus(
        calls = featureEnabled(BridgeyFeature.CALLS, current),
        notifications = featureEnabled(BridgeyFeature.NOTIFICATIONS, current),
        granted = appContext.hasCallControlPermissions(),
    )

    internal fun canShareCallStatus(): Boolean {
        val current = session ?: return false
        return mutableState.value is PairingState.Connected && offersCallStatus(current) &&
            mutableRemoteFeatures.value[BridgeyFeature.CALLS] == true &&
            mutableRemoteFeatures.value[BridgeyFeature.NOTIFICATIONS] == true
    }

    fun sendNotification(
        packageName: String,
        applicationName: String,
        notificationId: String,
        title: String,
        text: String,
        timestamp: Long,
        actions: List<ForwardedNotificationAction> = emptyList(),
        applicationIcon: String? = null,
        callType: String? = null,
    ) {
        val connectedSession = session ?: return
        fun allowed() = session === connectedSession && mutableState.value is PairingState.Connected &&
            isFeatureAvailable(BridgeyFeature.NOTIFICATIONS) && settings.isNotificationApplicationEnabled(packageName) &&
            (callType == null || canShareCallStatus())
        if (!allowed()) return
        scope.launch {
            if (!allowed()) return@launch
            val payload = JSONObject()
                .put("packageName", packageName.take(256))
                .put("applicationName", applicationName.take(128))
                .put("notificationId", notificationId.take(512))
                .put("title", title.take(1_024))
                .put("text", text.take(8_192))
                .put("timestamp", timestamp)
                .apply {
                    if (applicationIcon != null && applicationIcon.length <= MAX_NOTIFICATION_ICON_BASE64_LENGTH) {
                        put("applicationIcon", applicationIcon)
                    }
                    if (callType in setOf("incoming", "ongoing", "screening", "unknown")) {
                        put("callType", callType)
                    }
                }
                .put("actions", JSONArray().apply {
                    actions.take(4).forEach { action ->
                        put(JSONObject()
                            .put("actionToken", action.token)
                            .put("title", action.title.take(64))
                            .put("allowsReply", action.allowsReply))
                    }
                })
                .toString()
                .toByteArray()
            val encrypted = Crypto.encrypt(connectedSession.pairingKey!!, payload)
            if (!allowed()) return@launch
            if (connectedSession.send(
                    Message(
                        kind = "notifications.post",
                        sessionId = connectedSession.id,
                        messageId = UUID.randomUUID().toString(),
                        nonce = encrypted.nonce,
                        ciphertext = encrypted.ciphertext,
                    ),
                )
            ) {
                android.util.Log.i("Bridgey", "PLUGIN notification sent")
            }
        }
    }

    fun sendNotificationRemoved(notificationId: String) {
        sendNotificationReference("notifications.remove", notificationId)
    }

    private fun sendNotificationReference(kind: String, notificationId: String) {
        val connectedSession = session ?: return
        if (!isFeatureAvailable(BridgeyFeature.NOTIFICATIONS) || notificationId.isBlank()) return
        if (mutableState.value !is PairingState.Connected) return
        scope.launch {
            if (session !== connectedSession || mutableState.value !is PairingState.Connected) return@launch
            if (!isFeatureAvailable(BridgeyFeature.NOTIFICATIONS)) return@launch
            val payload = JSONObject()
                .put("notificationId", notificationId.take(512))
                .toString()
                .toByteArray()
            val encrypted = Crypto.encrypt(connectedSession.pairingKey!!, payload)
            connectedSession.send(
                Message(
                    kind = kind,
                    sessionId = connectedSession.id,
                    messageId = UUID.randomUUID().toString(),
                    nonce = encrypted.nonce,
                    ciphertext = encrypted.ciphertext,
                ),
            )
        }
    }

    fun findMac() {
        if (!isFeatureAvailable(BridgeyFeature.FIND_DEVICE)) return
        if (mutableState.value !is PairingState.Connected) return
        val current = session ?: return
        scope.launch { sendFindCommand(current, "find.start") }
    }

    fun stopFinding() {
        stopPhoneRinging()
        val current = session ?: return
        scope.launch { sendFindCommand(current, "find.stop") }
    }

    private fun sendFindCommand(current: Session, kind: String): Boolean {
        if (session !== current) return false
        // Disabling Find sends a final stop, but a build 51 Bluetooth peer cannot parse it.
        if ((current.bluetooth || current.relay != null) && mutableRemoteFeatures.value[BridgeyFeature.FIND_DEVICE] != true) return false
        if (kind == "find.start" && !isFeatureAvailable(BridgeyFeature.FIND_DEVICE)) return false
        if (mutableState.value !is PairingState.Connected) return false
        val payload = JSONObject().put("alertId", "active").toString().toByteArray()
        val encrypted = Crypto.encrypt(current.pairingKey!!, payload)
        return current.send(
            Message(
                kind = kind,
                sessionId = current.id,
                messageId = UUID.randomUUID().toString(),
                nonce = encrypted.nonce,
                ciphertext = encrypted.ciphertext,
            ),
        )
    }

    private fun receiveFindCommand(current: Session, message: Message, start: Boolean) {
        if (start && !isFeatureAvailable(BridgeyFeature.FIND_DEVICE)) return
        if (mutableState.value !is PairingState.Connected || message.sessionId != current.id) return
        val messageId = message.messageId ?: return
        if (!current.acceptMessageId(messageId)) return
        val plaintext = Crypto.decrypt(
            current.pairingKey!!,
            message.nonce ?: return fail("Invalid encrypted find-device message"),
            message.ciphertext ?: return fail("Invalid encrypted find-device message"),
        ) ?: return fail("Invalid encrypted find-device message")
        if (runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)).getString("alertId") }.getOrNull() != "active") {
            return fail("Invalid find-device message")
        }
        if (start) {
            startPhoneRinging()
            sendFindCommand(current, if (mutablePhoneRinging.value) "find.started" else "find.stopped")
        } else {
            stopPhoneRinging()
            mutableMacRinging.value = false
            sendFindCommand(current, "find.stopped")
        }
        android.util.Log.i("Bridgey", "PLUGIN find-device ${if (start) "started" else "stopped"}")
    }

    private fun startPhoneRinging() {
        if (mutablePhoneRinging.value) return
        val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
            ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
        val ringtone = RingtoneManager.getRingtone(appContext, uri) ?: return
        ringtone.audioAttributes = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_ALARM)
            .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) ringtone.isLooping = true
        findRingtone = ringtone
        mutablePhoneRinging.value = true
        ringtone.play()
    }

    private fun stopPhoneRinging() {
        runCatching { findRingtone?.stop() }
        findRingtone = null
        mutablePhoneRinging.value = false
    }

    fun sendFile(uri: Uri) {
        if (!isFeatureAvailable(BridgeyFeature.FILES)) {
            mutableFileTransferStatus.value = "File transfer is turned off on one of your devices"
            return
        }
        val connectedSession = session
        if (connectedSession == null || mutableState.value !is PairingState.Connected) {
            mutableFileTransferStatus.value = "Not connected — file was not sent"
            return
        }
        val transferId = UUID.randomUUID().toString()
        outgoingFileSources[transferId] = uri
        diagnostics.record("transfer", "send_started")
        updateFileTransfer(transferId, "Selected file", "Preparing…", true)
        val job = scope.launch(start = CoroutineStart.LAZY) {
            val resolver = appContext.contentResolver
            val metadata = runCatching {
                var name = "file"
                var size = -1L
                resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME).takeIf { it >= 0 }?.let { name = cursor.getString(it) ?: name }
                        cursor.getColumnIndex(OpenableColumns.SIZE).takeIf { it >= 0 && !cursor.isNull(it) }?.let { size = cursor.getLong(it) }
                    }
                }
                Triple(name.take(255), resolver.getType(uri) ?: "application/octet-stream", size)
            }.getOrElse {
                updateFileTransfer(transferId, "Selected file", "Could not read the selected file", false)
                return@launch
            }
            if (metadata.third < 0) {
                mutableFileTransferStatus.value = "This file provider did not report a file size"
                updateFileTransfer(transferId, metadata.first, mutableFileTransferStatus.value!!, false)
                return@launch
            }
            if (metadata.third > MAX_FILE_SIZE) {
                mutableFileTransferStatus.value = "File is larger than 10 GB"
                updateFileTransfer(transferId, metadata.first, mutableFileTransferStatus.value!!, false)
                return@launch
            }

            updateFileTransfer(transferId, metadata.first, "Preparing ${metadata.first}…", true)
            val digest = MessageDigest.getInstance("SHA-256")
            val hash = runCatching {
                resolver.openInputStream(uri)?.use { input ->
                    val buffer = ByteArray(FILE_CHUNK_SIZE)
                    while (true) {
                        coroutineContext.ensureActive()
                        val count = input.read(buffer)
                        if (count < 0) break
                        digest.update(buffer, 0, count)
                    }
                } ?: error("File unavailable")
                Base64.encodeToString(digest.digest(), Base64.NO_WRAP)
            }.getOrElse {
                mutableFileTransferStatus.value = "Could not read the selected file"
                updateFileTransfer(transferId, metadata.first, mutableFileTransferStatus.value!!, false)
                return@launch
            }

            val offerPayload = JSONObject()
                .put("transferId", transferId)
                .put("name", metadata.first)
                .put("mimeType", metadata.second)
                .put("size", metadata.third)
                .put("sha256", hash)
                .toString().toByteArray()
            coroutineContext.ensureActive()
            if (session !== connectedSession || !isFeatureAvailable(BridgeyFeature.FILES)) {
                removeFileTransfer(transferId, "File transfer unavailable")
                return@launch
            }
            val offer = Crypto.encrypt(connectedSession.pairingKey!!, offerPayload)
            val accepted = CompletableDeferred<Boolean>()
            pendingFileAccepts[transferId] = accepted
            if (!connectedSession.send(Message(
                    kind = "files.offer",
                    sessionId = connectedSession.id,
                    messageId = UUID.randomUUID().toString(),
                    transferId = transferId,
                    nonce = offer.nonce,
                    ciphertext = offer.ciphertext,
                ))) {
                pendingFileAccepts.remove(transferId)
                mutableFileTransferStatus.value = "Connection lost — file was not sent"
                updateFileTransfer(transferId, metadata.first, mutableFileTransferStatus.value!!, false)
                return@launch
            }
            updateFileTransfer(transferId, metadata.first, "Waiting for Mac…", true)
            val acceptTimeout = if (connectedSession.bluetooth) BluetoothService.FILE_TIMEOUT_MS else 10_000L
            if (withTimeoutOrNull(acceptTimeout) { accepted.await() } != true) {
                pendingFileAccepts.remove(transferId)
                if (transferId in cancelledTransferIds || outgoingFileJobs[transferId] == null) return@launch
                cancelStalledBluetoothTransfer(connectedSession, transferId)
                updateFileTransfer(transferId, metadata.first, "Mac did not accept the file", false)
                return@launch
            }

            val completed = CompletableDeferred<Boolean>()
            pendingFileCompletions[transferId] = completed
            val sent = runCatching {
                resolver.openInputStream(uri)?.use { input ->
                    val binary = connectedSession.binaryFiles
                    val buffer = ByteArray(when {
                        connectedSession.bluetooth -> BluetoothService.FILE_CHUNK_SIZE
                        binary -> BlockFrame.MAX_BYTES
                        else -> FILE_CHUNK_SIZE
                    })
                    var total = 0L
                    var sequence = 0L
                    val progress = TransferProgress(metadata.third)
                    while (true) {
                        coroutineContext.ensureActive()
                        val count = input.read(buffer)
                        if (count < 0) break
                        if (count == 0) continue
                        val data = if (count == buffer.size) buffer else buffer.copyOf(count)
                        val encrypted = if (binary) null else Crypto.encrypt(connectedSession.pairingKey!!, data)
                        check(connectedSession.sendFileChunk(Message(
                            kind = "files.chunk",
                            sessionId = connectedSession.id,
                            messageId = UUID.randomUUID().toString(),
                            transferId = transferId,
                            sequence = sequence++,
                            nonce = encrypted?.nonce,
                            ciphertext = encrypted?.ciphertext,
                            block = if (binary) data else null,
                        )))
                        total += count
                        progress.status(total)?.let {
                            updateFileTransfer(transferId, metadata.first, "Sending ${metadata.first}: $it", true)
                        }
                    }
                    updateFileTransfer(transferId, metadata.first, "Verifying ${metadata.first} on Mac…", true)
                } ?: error("File unavailable")
                coroutineContext.ensureActive()
                val completionPayload = Crypto.encrypt(
                    connectedSession.pairingKey!!,
                    JSONObject().put("transferId", transferId).put("sha256", hash).toString().toByteArray(),
                )
                check(connectedSession.send(Message(
                    kind = "files.complete",
                    sessionId = connectedSession.id,
                    messageId = UUID.randomUUID().toString(),
                    nonce = completionPayload.nonce,
                    ciphertext = completionPayload.ciphertext,
                )))
            }.isSuccess
            if (!sent) {
                pendingFileCompletions.remove(transferId)
                if (transferId in cancelledTransferIds || outgoingFileJobs[transferId] == null) return@launch
                cancelStalledBluetoothTransfer(connectedSession, transferId)
                updateFileTransfer(transferId, metadata.first, "File transfer failed", false)
                return@launch
            }
            val finishTimeout = if (connectedSession.bluetooth) BluetoothService.FILE_TIMEOUT_MS else 15_000L
            if (withTimeoutOrNull(finishTimeout) { completed.await() } == true) {
                outgoingFileSources.remove(transferId)
                updateFileTransfer(transferId, metadata.first, "${metadata.first} saved on Mac", false)
                diagnostics.record("transfer", "send_completed")
            } else {
                pendingFileCompletions.remove(transferId)
                if (transferId in cancelledTransferIds || outgoingFileJobs[transferId] == null) return@launch
                cancelStalledBluetoothTransfer(connectedSession, transferId)
                updateFileTransfer(transferId, metadata.first, "Mac did not confirm the saved file", false)
            }
        }
        outgoingFileJobs[transferId] = job
        job.invokeOnCompletion { outgoingFileJobs.remove(transferId, job) }
        job.start()
    }

    private fun cancelStalledBluetoothTransfer(current: Session, id: String) {
        if (current.bluetooth && session === current) {
            markTransferCancelled(id)
            current.send(Message("files.cancel", current.id, transferId = id))
        }
    }

    fun cancelFileTransfer(transferId: String) {
        val current = session
        markTransferCancelled(transferId)
        scope.launch {
            repeat(3) { attempt ->
                if (session === current) current?.send(Message(kind = "files.cancel", sessionId = current.id, transferId = transferId))
                if (attempt < 2) delay(250)
            }
        }
        outgoingFileJobs.remove(transferId)?.cancel()
        incomingFiles.remove(transferId)?.cancel()
        pendingFileAccepts.remove(transferId)?.complete(false)
        pendingFileCompletions.remove(transferId)?.complete(false)
        val name = mutableFileTransfers.value[transferId]?.name ?: "File"
        removeFileTransfer(transferId, "Transfer cancelled")
        diagnostics.record("transfer", "cancelled")
    }

    fun cancelFileTransfer() = mutableFileTransfers.value.values.filter { it.active }.forEach { cancelFileTransfer(it.id) }

    fun retryFileTransfer(transferId: String) {
        val uri = outgoingFileSources[transferId] ?: return
        if (session == null || mutableState.value !is PairingState.Connected) {
            removeFileTransfer(transferId, "Reconnect before retrying")
            return
        }
        if (!isFeatureAvailable(BridgeyFeature.FILES)) {
            removeFileTransfer(transferId, "File transfer is turned off on one of your devices")
            return
        }
        mutableFileTransfers.value = mutableFileTransfers.value.toMutableMap().apply { remove(transferId) }
        outgoingFileSources.remove(transferId)
        diagnostics.record("transfer", "retry_started")
        sendFile(uri)
    }

    fun diagnosticsReport(): String {
        val stateName = when (mutableState.value) {
            PairingState.Idle -> "idle"
            is PairingState.Connecting -> "connecting"
            is PairingState.Verification -> "verification"
            is PairingState.Connected -> "connected"
            is PairingState.Failed -> "failed"
        }
        val localFeatures = BridgeyFeature.entries.associateWith { settings.isEnabled(it, null) }
        return diagnostics.report(appContext, stateName, mutableFileTransfers.value.values, localFeatures, mutableRemoteFeatures.value)
    }

    fun clearTransferHistory() {
        val inactiveIds = mutableFileTransfers.value.values.filterNot(FileTransferState::active).map(FileTransferState::id)
        inactiveIds.forEach(outgoingFileSources::remove)
        mutableFileTransfers.value = mutableFileTransfers.value.filterValues(FileTransferState::active)
        refreshFileTransferSummary()
    }

    fun stop() {
        pause()
        scope.cancel()
    }

    fun pause() {
        interruptedLan = null
        cancelBluetooth()
        val current = session
        session = null
        current?.close()
        stopPhoneRinging()
        mutableMacRinging.value = false
        mutableRemoteBattery.value = null
        clearPingStatus()
        quickActions.reset()
        mutableRemoteFeatures.value = defaultFeatureState()
        server?.close()
        server = null
        acceptJob?.cancel()
        acceptJob = null
        stopRelay()
        pendingClipboardSends.values.forEach { it(ClipboardSendResult.NOT_CONNECTED) }
        pendingClipboardSends.clear()
        pendingFileAccepts.values.forEach { it.complete(false) }
        pendingFileAccepts.clear()
        pendingFileCompletions.values.forEach { it.complete(false) }
        pendingFileCompletions.clear()
        incomingFiles.values.forEach(IncomingFileTransfer::cancel)
        incomingFiles.clear()
        outgoingFileJobs.values.forEach(Job::cancel)
        outgoingFileJobs.clear()
        mutableFileTransfers.value = recoverInterruptedTransfers(mutableFileTransfers.value)
        refreshFileTransferSummary("File transfer interrupted")
        mutableState.value = PairingState.Idle
    }

    private fun handle(
        socket: Closeable,
        initiatedLocally: Boolean,
        peerHint: String?,
        invitationID: String? = null,
        relay: RelayProfile? = null,
        returningPeer: String? = null,
        selection: NearbySelection? = null,
        legacy07: Boolean = false,
    ) {
        val current = synchronized(this) {
            if (session != null || acceptJob == null || (relay != null && configuredRelay.value !== relay) ||
                (initiatedLocally && mutableState.value !is PairingState.Connecting) ||
                (!initiatedLocally && mutableState.value != PairingState.Idle)
            ) {
                socket.close()
                return
            }
            if (relay == null) runCatching { relaySocket?.close() }
            runCatching {
                when (socket) {
                    is Socket -> {
                        socket.keepAlive = true
                        socket.tcpNoDelay = true
                        socket.soTimeout = HEARTBEAT_INTERVAL_MILLIS.toInt()
                        Session(socket, socket.getInputStream(), socket.getOutputStream(), invitationID, relay)
                    }
                    is BluetoothSocket -> Session(socket, socket.inputStream, socket.outputStream, null, null)
                    else -> error("Unknown transport")
                }
            }.getOrElse {
                socket.close()
                if (initiatedLocally) mutableState.value = PairingState.Idle
                return
            }.also {
                it.initiatedLocally = initiatedLocally
                it.returningPeer = returningPeer
                it.legacy07 = legacy07
                it.selection = selection
                session = it
                if (relay != null) mutableState.value = PairingState.Connecting(relay.host)
            }
        }
        mutableRemoteBattery.value = null
        clearPingStatus()
        quickActions.reset()
        mutableRemoteFeatures.value = defaultFeatureState(bluetooth = current.bluetooth || current.relay != null)
        if (relay == null && !current.bluetooth) {
            diagnostics.record("transport", "lan_ready", if (initiatedLocally) "outgoing" else "incoming")
        }
        // L2CAP streams have no SO_TIMEOUT. Close a stalled read from an independent job.
        val watchdog = if (current.bluetooth) scope.launch {
            while (session === current) {
                delay(HEARTBEAT_INTERVAL_MILLIS)
                if (session !== current) break
                val elapsed = SystemClock.elapsedRealtime() - current.lastReceivedAtMillis
                if (elapsed >= 30_000 && mutableState.value !is PairingState.Verification) {
                    current.close()
                    break
                }
                if (mutableState.value is PairingState.Connected && !current.send(
                    Message(kind = "heartbeat.ping", sessionId = current.id, messageId = UUID.randomUUID().toString()),
                )) current.close()
            }
        } else null
        val result = runCatching {
            if (initiatedLocally) {
                current.peerName = peerHint ?: "Mac"
                current.id = UUID.randomUUID().toString()
                if (legacy07) require(returningPeer != null && migration.permits(returningPeer, trust.identityKey(returningPeer)))
                current.sendOffer()
            }
            while (true) {
                try {
                    val message = current.readMessage { session === current } ?: break
                    receive(current, message)
                } catch (_: SocketTimeoutException) {
                    if (session !== current || current.remoteTag == null) break
                    if (mutableState.value is PairingState.Connected) {
                        if (heartbeatExpired(
                                supported = current.heartbeatSupported,
                                lastReceivedAtMillis = current.lastReceivedAtMillis,
                                nowMillis = SystemClock.elapsedRealtime(),
                            )
                        ) {
                            android.util.Log.w("Bridgey", "TRANSPORT heartbeat timed out")
                            break
                        }
                        if (!current.send(Message(
                                kind = "heartbeat.ping",
                                sessionId = current.id,
                                messageId = UUID.randomUUID().toString(),
                            ))
                        ) break
                    }
                }
            }
        }
        watchdog?.cancel()
        current.close()
        if (session === current && (mutableState.value is PairingState.Connected || relay != null || returningPeer != null ||
                (!initiatedLocally && current.id.isEmpty()))) {
            if (mutableState.value is PairingState.Connected && relay == null && !current.bluetooth) {
                interruptedLan = current.remoteDeviceId
            } else if (returningPeer != null) {
                automaticRetryAfter = SystemClock.elapsedRealtime() + 12_000
            }
            session = null
            cancelIncomingFiles()
            stopPhoneRinging()
            mutableMacRinging.value = false
            mutableRemoteBattery.value = null
            clearPingStatus()
            quickActions.reset()
            mutableRemoteFeatures.value = defaultFeatureState()
            mutableState.value = PairingState.Idle
            diagnostics.record("transport", "disconnected", "reconnecting")
            android.util.Log.i("Bridgey", "TRANSPORT disconnected")
        } else if (session === current) {
            result.exceptionOrNull()?.let {
                android.util.Log.w("Bridgey", "PAIRING disconnected before confirmation")
            }
            fail(when {
                invitationID != null -> appContext.getString(R.string.qr_failed)
                current.bluetooth -> appContext.getString(R.string.bt_connect_failed)
                else -> "Pairing connection lost"
            })
        }
    }

    private fun receive(current: Session, message: Message) {
        if (session !== current) return
        if (current.channel == null) {
            require(message.kind == (if (current.initiatedLocally) "pairing.answer" else "pairing.offer"))
            require(UUID.fromString(message.sessionId).toString() == message.sessionId)
            require(message.deviceId == null && message.deviceName == null && message.identityKey == null)
        } else {
            require(message.sessionId == current.id && message.kind !in setOf("pairing.offer", "pairing.answer"))
            if (current.remoteTag == null) require(message.kind == "pairing.intro" || message.kind == "pairing.cancel")
            if (!current.localConfirmed || !current.remoteConfirmed) require(message.kind.startsWith("pairing."))
        }
        if (current.bluetooth) {
            require(message.kind in BluetoothService.kinds && message.sessionId == current.id)
            require(message.kind.startsWith("pairing.") || current.remoteConfirmed && current.localConfirmed)
        }
        current.relay?.let { profile ->
            require(configuredRelay.value === profile && trust.identityKey(profile.peer) != null)
            require(current.allowsRelayMessage(message.kind))
            if (message.kind != "pairing.offer") require(message.sessionId == current.id)
            when (message.kind) {
                "pairing.offer" -> require(current.pairingKey == null)
                "pairing.intro" -> require(current.channel != null)
                "pairing.confirm" -> require(current.pairingKey != null && !current.remoteConfirmed)
                "pairing.answer" -> throw IllegalArgumentException()
                "pairing.cancel" -> return dismiss()
                else -> require(current.localConfirmed && current.remoteConfirmed)
            }
        }
        when (message.kind) {
            "relay.offer" -> receiveRelayOffer(current, message)
            "quick.request", "quick.result", "media.state" -> receiveQuickPayload(current, message)
            "heartbeat.ping" -> {
                if (message.sessionId != current.id || mutableState.value !is PairingState.Connected) return
                current.heartbeatSupported = true
                current.send(Message(kind = "heartbeat.pong", sessionId = current.id, messageId = message.messageId))
            }
            "heartbeat.pong" -> {
                if (message.sessionId == current.id && mutableState.value is PairingState.Connected) {
                    current.heartbeatSupported = true
                }
            }
            "pairing.offer" -> {
                require(!current.initiatedLocally && current.pairingKey == null)
                current.id = message.sessionId
                current.peerName = "Mac"
                current.acceptShare(requireNotNull(message.publicKey))
            }
            "pairing.answer" -> {
                require(current.initiatedLocally && current.pairingKey == null && message.sessionId == current.id)
                current.acceptShare(requireNotNull(message.publicKey))
                sendIntro(current)
            }
            "pairing.intro" -> {
                val channel = requireNotNull(current.channel)
                val tag = requireNotNull(message.deviceId)
                require(current.remoteTag == null && tag.matches(Regex("[A-Za-z0-9+/]{43}=")))
                require(message.messageId == current.invitationID)
                current.remoteTag = tag
                val known = trust.trustedDevices.value.firstOrNull {
                    val key = trust.identityKey(it.id) ?: return@firstOrNull false
                    channel.tag(it.id, key, local = false) == tag
                }
                current.relay?.let { require(known?.id == it.peer) }
                current.returningPeer?.let { require(known?.id == it) }
                if (current.legacy07) require(known != null && migration.permits(known.id, trust.identityKey(known.id)))
                if (known != null) {
                    current.remoteDeviceId = known.id
                    current.peerName = known.name
                }
                if (!current.initiatedLocally) sendIntro(current)
                authenticateOrPrompt(current, explicitRequest = !current.initiatedLocally && message.manualPairing &&
                    !current.bluetooth && current.relay == null && current.invitationID == null)
            }
            "pairing.confirm" -> {
                require(current.remoteTag != null && !current.remoteConfirmed)
                val remoteId = requireNotNull(message.deviceId)
                require(UUID.fromString(remoteId).toString() == remoteId)
                val identityKey = message.identityKey ?: return fail("Invalid pairing confirmation")
                val proof = message.proof ?: return fail("Invalid pairing confirmation")
                val signature = message.signature ?: return fail("Invalid pairing confirmation")
                require(current.channel!!.tag(remoteId, identityKey, local = false) == current.remoteTag)
                if (current.remoteDeviceId.isNotEmpty()) require(current.remoteDeviceId == remoteId)
                val pinnedKey = trust.identityKey(remoteId)
                if (current.legacy07) require(remoteId == current.returningPeer && pinnedKey == identityKey &&
                    migration.permits(remoteId, pinnedKey))
                if (pinnedKey != null && pinnedKey != identityKey) return fail("Pinned identity changed")
                if (
                    !Crypto.verifyConfirmationProof(
                        current.pairingKey!!,
                        current.id,
                        remoteId,
                        identityKey,
                        proof,
                    ) || !Crypto.verifySignature(identityKey, authTranscript(current), signature)
                ) return fail("Pairing authentication failed")
                current.remoteDeviceId = remoteId
                current.remoteIdentityKey = identityKey
                current.remoteConfirmed = true
                val selection = current.selection
                if (selection != null) {
                    require(current.initiatedLocally && mutableState.value is PairingState.Verification &&
                        selection.matches(remoteId, identityKey))
                    confirm(current)
                } else {
                    completeIfConfirmed(current)
                }
            }
            "pairing.cancel" -> cancel()
            "features.update" -> receiveFeatureState(current, message)
            "clipboard.update" -> receiveClipboard(current, message, rich = false)
            "clipboard.rich" -> receiveClipboard(current, message, rich = true)
            "clipboard.ack" -> {
                val messageId = message.messageId ?: return
                pendingClipboardSends.remove(messageId)?.let { callback ->
                    mutableClipboardStatus.value = appContext.getString(R.string.delivery)
                    callback(ClipboardSendResult.DELIVERED)
                    android.util.Log.i("Bridgey", "PLUGIN clipboard acknowledged")
                }
            }
            "clipboard.rejected" -> {
                val messageId = message.messageId ?: return
                pendingClipboardSends.remove(messageId)?.let { callback ->
                    mutableClipboardStatus.value = appContext.getString(R.string.clipboard_mac_off)
                    callback(ClipboardSendResult.DISABLED)
                }
            }
            "notifications.dismiss" -> receiveNotificationDismiss(current, message)
            "notifications.action" -> receiveNotificationAction(current, message)
            "calls.request" -> receiveCallRequest(current, message)
            "find.start" -> receiveFindCommand(current, message, start = true)
            "find.stop" -> receiveFindCommand(current, message, start = false)
            "find.started" -> receiveFindAcknowledgement(current, message, started = true)
            "find.stopped" -> receiveFindAcknowledgement(current, message, started = false)
            "ping.request" -> receivePing(current, message)
            "ping.ack" -> {
                if (session !== current || message.sessionId != current.id || mutableState.value !is PairingState.Connected) return
                val messageId = message.messageId ?: return
                if (pendingPingId == messageId) pendingPingId = null
            }
            "battery.update" -> receiveBattery(current, message)
            "files.accept" -> message.transferId?.let { pendingFileAccepts.remove(it)?.complete(true) }
            "files.chunk.ack" -> current.fileAcks?.acknowledge(message.transferId, message.sequence)
            "files.complete.ack" -> message.transferId?.let { pendingFileCompletions.remove(it)?.complete(true) }
            "files.offer" -> {
                if (featureEnabled(BridgeyFeature.FILES, current) &&
                    ((!current.bluetooth && current.relay == null) || mutableRemoteFeatures.value[BridgeyFeature.FILES] == true)) {
                    receiveFileOffer(current, message)
                } else {
                    current.send(Message(kind = "files.rejected", sessionId = current.id, transferId = message.transferId))
                    sendFeatureState()
                }
            }
            "files.rejected" -> message.transferId?.let { transferId ->
                pendingFileAccepts.remove(transferId)?.complete(false)
                outgoingFileJobs.remove(transferId)?.cancel()
                removeFileTransfer(transferId, "File transfer is turned off on Mac")
            }
            // Once an offer has been accepted, let that transfer finish even if the
            // setting changes. Disabling Files blocks the next offer instead.
            "input.session.start", "input.session.started", "input.session.stop" -> receiveRemoteInput(current, message)
            "screen.offer", "screen.accept", "screen.hevc.offer", "screen.hevc.accept", "screen.hevc.failed",
                "screen.frame", "screen.ack", "screen.stop", "screen.touch", "screen.viewer.resumed" -> {
                require(!current.legacy07 && !current.bluetooth && current.relay == null && mutableState.value is PairingState.Connected)
                if (current.acceptMessageId(requireNotNull(message.messageId))) screen.receive(message)
            }
            "files.chunk" -> receiveFileChunk(current, message)
            "files.complete" -> receiveFileComplete(current, message)
            "files.cancel" -> receiveFileCancel(message.transferId)
            "files.cancel.ack" -> message.transferId?.let { removeFileTransfer(it, "Transfer cancelled") }
        }
    }

    private fun receiveNotificationDismiss(current: Session, message: Message) {
        if (!isFeatureAvailable(BridgeyFeature.NOTIFICATIONS)) {
            sendFeatureState()
            return
        }
        if (mutableState.value !is PairingState.Connected || message.sessionId != current.id) return
        val messageId = message.messageId ?: return
        if (!current.acceptMessageId(messageId)) return
        val plaintext = Crypto.decrypt(
            current.pairingKey!!,
            message.nonce ?: return fail("Invalid encrypted notification command"),
            message.ciphertext ?: return fail("Invalid encrypted notification command"),
        ) ?: return fail("Invalid encrypted notification command")
        val notificationId = runCatching {
            JSONObject(plaintext.toString(Charsets.UTF_8)).getString("notificationId")
        }.getOrNull()?.takeIf { it.isNotBlank() && it.length <= 512 }
            ?: return fail("Invalid notification command")
        BridgeyNotificationListenerService.dismiss(notificationId)
        diagnostics.record("notification", "dismiss_requested")
    }

    private fun receiveCallRequest(current: Session, message: Message) {
        val messageId = message.messageId ?: return
        if (mutableState.value !is PairingState.Connected || message.sessionId != current.id || !current.acceptMessageId(messageId)) return
        if (!isFeatureAvailable(BridgeyFeature.CALLS)) {
            current.send(Message(kind = "calls.rejected", sessionId = current.id, messageId = messageId))
            sendFeatureState()
            return
        }
        val now = SystemClock.elapsedRealtime()
        if (lastRemoteCallRequestAt != 0L && now - lastRemoteCallRequestAt < 3_000) {
            current.send(Message(kind = "calls.rejected", sessionId = current.id, messageId = messageId))
            return
        }
        val nonce = message.nonce ?: return fail("Invalid encrypted call request")
        val ciphertext = message.ciphertext ?: return fail("Invalid encrypted call request")
        val plaintext = Crypto.decrypt(
            current.pairingKey!!,
            nonce,
            ciphertext,
        ) ?: return fail("Invalid encrypted call request")
        val number = runCatching {
            JSONObject(plaintext.toString(Charsets.UTF_8)).getString("number")
        }.getOrNull()?.let(::normalizedPhoneNumber)
        if (number == null) {
            current.send(Message(kind = "calls.rejected", sessionId = current.id, messageId = messageId))
            return
        }
        lastRemoteCallRequestAt = now
        val result = remoteCallRequest.execute(number, settings.state.value.calls.directDial)
        current.send(Message(kind = result.wireKind, sessionId = current.id, messageId = messageId))
        diagnostics.record("calls", "request", outcome = result.name.lowercase())
    }

    private fun receiveNotificationAction(current: Session, message: Message) {
        if (!isFeatureAvailable(BridgeyFeature.NOTIFICATIONS)) {
            sendFeatureState()
            return
        }
        if (mutableState.value !is PairingState.Connected || message.sessionId != current.id) return
        val messageId = message.messageId ?: return
        if (!current.acceptMessageId(messageId)) return
        val plaintext = Crypto.decrypt(
            current.pairingKey!!,
            message.nonce ?: return fail("Invalid encrypted notification action"),
            message.ciphertext ?: return fail("Invalid encrypted notification action"),
        ) ?: return fail("Invalid encrypted notification action")
        val payload = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull()
            ?: return fail("Invalid notification action")
        val notificationId = payload.optString("notificationId")
        val actionToken = payload.optString("actionToken")
        val replyText = payload.optString("replyText").takeIf { payload.has("replyText") }
        if (notificationId.isBlank() || notificationId.length > 512 ||
            !actionToken.matches(Regex("[0-9a-f]{64}")) ||
            (replyText?.length ?: 0) > 4_096) return fail("Invalid notification action")
        BridgeyNotificationListenerService.perform(notificationId, actionToken, replyText)
        diagnostics.record("notification", if (replyText == null) "action_requested" else "reply_requested")
    }

    private fun receiveClipboard(current: Session, message: Message, rich: Boolean) {
        if (!settings.isEnabled(BridgeyFeature.CLIPBOARD, current.remoteDeviceId)) {
            current.send(Message(kind = "clipboard.rejected", sessionId = current.id, messageId = message.messageId))
            sendFeatureState()
            return
        }
        if (mutableState.value !is PairingState.Connected || message.sessionId != current.id) return
        val messageId = message.messageId ?: return
        if (!current.acceptMessageId(messageId)) return
        val plaintext = Crypto.decrypt(
            current.pairingKey!!,
            message.nonce ?: return,
            message.ciphertext ?: return,
        ) ?: return fail("Invalid encrypted clipboard message")
        val clip = if (rich) {
            val content = RichClipboardContent.decode(plaintext)
                ?: return fail("Invalid rich clipboard message")
            ClipData.newHtmlText("Bridgey", content.text, content.html)
        } else {
            val text = plaintext.toString(Charsets.UTF_8)
            if (!clipboardTextFits(text)) return fail("Invalid clipboard message")
            ClipData.newPlainText("Bridgey", text)
        }
        appContext.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
        diagnostics.record("clipboard", if (rich) "rich_received" else "text_received")
        android.util.Log.i("Bridgey", "PLUGIN clipboard received")
        current.send(Message(kind = "clipboard.ack", sessionId = current.id, messageId = messageId))
    }

    private fun receiveFindAcknowledgement(current: Session, message: Message, started: Boolean) {
        if (mutableState.value !is PairingState.Connected || message.sessionId != current.id) return
        val messageId = message.messageId ?: return
        if (!current.acceptMessageId(messageId)) return
        val plaintext = Crypto.decrypt(
            current.pairingKey!!,
            message.nonce ?: return fail("Invalid encrypted find-device acknowledgement"),
            message.ciphertext ?: return fail("Invalid encrypted find-device acknowledgement"),
        ) ?: return fail("Invalid encrypted find-device acknowledgement")
        if (runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)).getString("alertId") }.getOrNull() != "active") {
            return fail("Invalid find-device acknowledgement")
        }
        mutableMacRinging.value = started && isFeatureAvailable(BridgeyFeature.FIND_DEVICE)
    }

    private fun receiveFileOffer(current: Session, message: Message) {
        if (mutableState.value !is PairingState.Connected || message.sessionId != current.id) return
        val messageId = message.messageId ?: return
        if (!current.acceptMessageId(messageId)) return
        val plaintext = Crypto.decrypt(
            current.pairingKey!!,
            message.nonce ?: return fail("Invalid encrypted file offer"),
            message.ciphertext ?: return fail("Invalid encrypted file offer"),
        ) ?: return fail("Invalid encrypted file offer")
        val payload = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull()
            ?: return fail("Invalid file offer")
        val transferId = payload.optString("transferId")
        val name = payload.optString("name")
        val mimeType = payload.optString("mimeType", "application/octet-stream")
        val size = payload.optLong("size", -1)
        val hash = payload.optString("sha256")
        if (runCatching { UUID.fromString(transferId) }.isFailure || name.isBlank() || size !in 0..MAX_FILE_SIZE ||
            runCatching { Base64.decode(hash, Base64.DEFAULT).size == 32 }.getOrDefault(false).not() ||
            incomingFiles.containsKey(transferId)
        ) return fail("Invalid file offer")
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            return fail("Receiving files requires Android 10 or newer")
        }
        val transfer = runCatching {
            IncomingFileTransfer(appContext, transferId, name, mimeType, size, hash)
        }.getOrElse { return fail("Could not create file in Downloads") }
        incomingFiles[transferId] = transfer
        updateFileTransfer(transferId, transfer.displayName, "Receiving ${transfer.displayName}: ${transfer.progress.status(0, force = true)}", true)
        current.send(Message(kind = "files.accept", sessionId = current.id, transferId = transferId))
        android.util.Log.i("Bridgey", "PLUGIN file accepted")
    }

    private fun receiveFileChunk(current: Session, message: Message) {
        if (mutableState.value !is PairingState.Connected || message.sessionId != current.id) return
        val messageId = message.messageId ?: return
        if (!current.acceptMessageId(messageId)) return
        val transferId = message.transferId ?: return
        val transfer = incomingFiles[transferId] ?: run {
            if (transferId in cancelledTransferIds) return
            return fail("Unknown file transfer")
        }
        val chunk = message.block ?: Crypto.decrypt(
            current.pairingKey!!,
            message.nonce ?: return fail("Invalid encrypted file chunk"),
            message.ciphertext ?: return fail("Invalid encrypted file chunk"),
        ) ?: return fail("Invalid encrypted file chunk")
        if ((current.bluetooth && chunk.size > BluetoothService.FILE_CHUNK_SIZE) ||
            !runCatching { transfer.append(chunk, message.sequence ?: -1) }.isSuccess) {
            incomingFiles.remove(transfer.transferId)?.cancel()
            return fail("Invalid file data")
        }
        transfer.progress.status(transfer.receivedSize)?.let {
            updateFileTransfer(transferId, transfer.displayName, "Receiving ${transfer.displayName}: $it", true)
        }
        current.send(
            Message(
                kind = "files.chunk.ack",
                sessionId = current.id,
                transferId = transferId,
                sequence = message.sequence,
            ),
        )
    }

    private fun receiveFileComplete(current: Session, message: Message) {
        if (mutableState.value !is PairingState.Connected || message.sessionId != current.id) return
        val messageId = message.messageId ?: return
        if (!current.acceptMessageId(messageId)) return
        val plaintext = Crypto.decrypt(
            current.pairingKey!!,
            message.nonce ?: return fail("Invalid encrypted file completion"),
            message.ciphertext ?: return fail("Invalid encrypted file completion"),
        ) ?: return fail("Invalid encrypted file completion")
        val payload = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull()
            ?: return fail("Invalid file completion")
        val transferId = payload.optString("transferId")
        val transfer = incomingFiles.remove(transferId) ?: run {
            if (transferId in cancelledTransferIds) return
            return fail("Unknown file transfer")
        }
        val savedUri = runCatching { transfer.finish(payload.optString("sha256")) }.getOrNull()
        if (savedUri == null) {
            transfer.cancel()
            mutableFileTransferStatus.value = "File verification failed"
            return fail("File verification failed")
        }
        // Release the transfer guard only after the receipt is on the wire.
        current.send(Message(kind = "files.complete.ack", sessionId = current.id, transferId = transferId))
        updateFileTransfer(transferId, transfer.displayName, "${transfer.displayName} saved to Download/Bridgey", false)
        ReceivedFileNotifier.show(appContext, transfer.displayName, transfer.mimeType, savedUri)
        android.util.Log.i("Bridgey", "PLUGIN file received")
    }

    private fun receiveFileCancel(transferId: String?) {
        if (transferId == null) return
        markTransferCancelled(transferId)
        incomingFiles.remove(transferId)?.cancel()
        outgoingFileJobs.remove(transferId)?.cancel()
        pendingFileAccepts.remove(transferId)?.complete(false)
        pendingFileCompletions.remove(transferId)?.complete(false)
        removeFileTransfer(transferId, "Transfer cancelled by Mac")
        session?.send(Message(kind = "files.cancel.ack", sessionId = session?.id ?: return, transferId = transferId))
        android.util.Log.i("Bridgey", "PLUGIN file cancellation received")
    }

    private fun markTransferCancelled(transferId: String) {
        cancelledTransferIds += transferId
        while (cancelledTransferIds.size > 64) cancelledTransferIds.firstOrNull()?.let(cancelledTransferIds::remove)
    }

    private fun updateFileTransfer(id: String, name: String, status: String, active: Boolean) {
        mutableFileTransfers.value = mutableFileTransfers.value.toMutableMap().apply {
            val percent = Regex("(\\d{1,3})%").find(status)?.groupValues?.get(1)?.toIntOrNull()?.coerceIn(0, 100)
            val previous = get(id)
            put(id, FileTransferState(
                id = id,
                name = name,
                status = status,
                active = active,
                progressPercent = percent,
                startedAtMillis = previous?.startedAtMillis ?: System.currentTimeMillis(),
                retryable = !active && outgoingFileSources.containsKey(id),
            ))
        }
        pruneTransferHistory()
        refreshFileTransferSummary(status)
    }

    private fun removeFileTransfer(id: String, status: String) {
        mutableFileTransfers.value[id]?.let { previous ->
            mutableFileTransfers.value = mutableFileTransfers.value.toMutableMap().apply {
                put(id, previous.copy(
                    status = status,
                    active = false,
                    progressPercent = null,
                    retryable = outgoingFileSources.containsKey(id),
                ))
            }
        }
        pruneTransferHistory()
        refreshFileTransferSummary(status)
    }

    private fun pruneTransferHistory() {
        val active = mutableFileTransfers.value.values.filter(FileTransferState::active)
        val history = mutableFileTransfers.value.values.filterNot(FileTransferState::active)
            .sortedByDescending(FileTransferState::startedAtMillis)
            .take(MAX_TRANSFER_HISTORY)
        mutableFileTransfers.value = (active + history).associateBy(FileTransferState::id)
    }

    private fun refreshFileTransferSummary(fallback: String? = null) {
        val activeTransfers = mutableFileTransfers.value.values.filter { it.active }
        mutableFileTransferActive.value = activeTransfers.isNotEmpty()
        mutableFileTransferStatus.value = activeTransfers.firstOrNull()?.status ?: fallback
    }

    private fun sendIntro(current: Session) {
        val tag = current.channel!!.tag(localDeviceId, identity.publicKey(), local = true)
        current.localTag = tag
        require(current.send(Message(kind = "pairing.intro", sessionId = current.id, deviceId = tag,
            messageId = current.invitationID, manualPairing = current.selection != null)))
    }

    private fun authenticateOrPrompt(current: Session, explicitRequest: Boolean = false) {
        if (session !== current) return
        if (!explicitRequest && current.selection == null && trust.identityKey(current.remoteDeviceId) != null) {
            confirm(current)
        } else if (current.relay != null || current.returningPeer != null) {
            current.close()
        } else {
            val request = PairingState.Verification(current.peerName, current.code!!, current.selection != null)
            mutableState.value = request
            if (explicitRequest || current.selection != null) scope.launch {
                delay(90_000)
                if (session === current && mutableState.value === request) current.close()
            }
        }
    }

    private fun confirm(current: Session) {
        current.localConfirmed = true
        val identityKey = identity.publicKey()
        current.send(
            Message(
                kind = "pairing.confirm",
                sessionId = current.id,
                deviceId = localDeviceId,
                identityKey = identityKey,
                proof = Crypto.confirmationProof(current.pairingKey!!, current.id, localDeviceId, identityKey),
                signature = identity.sign(authTranscript(current)),
            ),
        )
        completeIfConfirmed(current)
    }

    private fun authTranscript(current: Session): ByteArray = current.transcript()

    private fun completeIfConfirmed(current: Session) {
        if (current.localConfirmed && current.remoteConfirmed) {
            if (session !== current) return
            if (current.legacy07) {
                val id = current.remoteDeviceId
                require(id == current.returningPeer && current.remoteIdentityKey == trust.identityKey(id) &&
                    migration.permits(id, current.remoteIdentityKey))
            } else migration.retire(current.remoteDeviceId)
            interruptedLan = null
            if (current.relay == null && !current.bluetooth) {
                automaticRetryAfter = 0
                relayReturnAfter = 0
            }
            trust.save(current.remoteDeviceId, current.peerName, current.remoteIdentityKey!!)
            mutableState.value = PairingState.Connected(current.remoteDeviceId, current.peerName)
            diagnostics.record("pairing", "connected")
            sendFeatureState()
            android.util.Log.i("Bridgey", "PAIRING verified")
        }
    }

    // Refresh the call card once per grant. A settings update or reconnect must not replay actions.
    private fun refreshActiveCalls(current: Session) {
        if (session !== current) return
        if (current.callStatusChanged(canShareCallStatus())) {
            BridgeyNotificationListenerService.callPermissionsChanged()
        }
    }

    private fun sendFeatureState() {
        val current = session ?: return
        if (mutableState.value !is PairingState.Connected || current.pairingKey == null) return
        val featureValues = JSONObject()
        BridgeyFeature.entries.forEach { feature ->
            featureValues.put(feature.key, featureEnabled(feature, current))
        }
        // This is a local grant, independent of outgoing call requests and peer permissions.
        featureValues.put("screen_v1", !current.legacy07 && current.relay == null && !current.bluetooth)
        featureValues.put(VideoUnit.CAPABILITY, featureValues.optBoolean("screen_v1") && HevcCodec.canDecode)
        featureValues.put(BlockFrame.CAPABILITY, !current.legacy07)
        featureValues.put("call_status", offersCallStatus(current))
        current.relay?.let { featureValues.put(RelayProfile.EXTENDED, it.extended) }
        val payload = JSONObject()
            .put("version", 1)
            .put("features", featureValues)
            .put("name", localDeviceName)
            .toString()
            .toByteArray()
        val encrypted = Crypto.encrypt(current.pairingKey!!, payload)
        val sent = current.send(
            Message(
                kind = "features.update",
                sessionId = current.id,
                messageId = UUID.randomUUID().toString(),
                nonce = encrypted.nonce,
                ciphertext = encrypted.ciphertext,
            ),
        )
        if (sent) refreshActiveCalls(current)
    }

    private fun receiveFeatureState(current: Session, message: Message) {
        if (mutableState.value !is PairingState.Connected || message.sessionId != current.id) return
        val messageId = message.messageId ?: return
        if (!current.acceptMessageId(messageId)) return
        val plaintext = Crypto.decrypt(
            current.pairingKey!!,
            message.nonce ?: return,
            message.ciphertext ?: return,
        ) ?: return fail("Invalid encrypted feature state")
        val payload = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull()
            ?: return fail("Invalid feature state")
        val values = payload.optJSONObject("features") ?: return fail("Invalid feature state")
        if (payload.optInt("version") != 1) return
        val received = peerFeatures(values) ?: return fail("Invalid feature state")
        val name = payload.optString("name").filterNot(Char::isISOControl).trim().take(64)
        if (name.isNotEmpty() && name != current.peerName && session === current) {
            current.peerName = name
            trust.save(current.remoteDeviceId, name, current.remoteIdentityKey!!)
            mutableState.value = PairingState.Connected(current.remoteDeviceId, name)
        }
        if (session !== current) return
        current.binaryFiles = !current.legacy07 && values.opt(BlockFrame.CAPABILITY) == true
        if (!current.legacy07 && !current.bluetooth && current.relay == null && values.opt("screen_v1") == true) {
            screen.bind(current.id, values.opt(VideoUnit.CAPABILITY) == true && HevcCodec.canEncode, HevcCodec.canDecode,
                touch = values.opt("screen_touch_v1") == true, autoView = values.opt("screen_auto_view_v1") == true,
                viewerPause = values.opt("screen_viewer_pause_v1") == true) { frame ->
                session === current && mutableState.value is PairingState.Connected && current.send(frame)
            }
        } else screen.disconnect()
        // Start with the basic set. Only advertise more after this authenticated Mac acknowledges.
        if (current.relay != null && current.updateRelayAccess(values.opt(RelayProfile.EXTENDED) == true)) {
            mutableExtendedRelay.value = current.extendedRelay
            sendFeatureState()
        }
        mutableRemoteFeatures.value = received
        refreshActiveCalls(current)
        quickActions.policyChanged()
        if (received[BridgeyFeature.CLIPBOARD] == false) mutableClipboardStatus.value = null
        if (received[BridgeyFeature.BATTERY] == false) mutableRemoteBattery.value = null
        if (received[BridgeyFeature.PING] == false) clearPingStatus()
        if (received[BridgeyFeature.FIND_DEVICE] == false) {
            stopPhoneRinging()
            mutableMacRinging.value = false
        }
    }

    private fun receiveBattery(current: Session, message: Message) {
        if (!featureEnabled(BridgeyFeature.BATTERY, current)) return
        if (mutableState.value !is PairingState.Connected || message.sessionId != current.id) return
        val messageId = message.messageId ?: return
        if (!current.acceptMessageId(messageId)) return
        val plaintext = Crypto.decrypt(
            current.pairingKey!!,
            message.nonce ?: return fail("Invalid encrypted battery status"),
            message.ciphertext ?: return fail("Invalid encrypted battery status"),
        ) ?: return fail("Invalid encrypted battery status")
        val payload = runCatching { JSONObject(plaintext.toString(Charsets.UTF_8)) }.getOrNull()
            ?: return fail("Invalid battery status")
        val level = payload.optInt("level", -1)
        if (level !in 0..100 || payload.opt("isCharging") !is Boolean) return fail("Invalid battery status")
        mutableRemoteBattery.value = RemoteBatteryStatus(level, payload.getBoolean("isCharging"))
        android.util.Log.i("Bridgey", "PLUGIN battery received")
    }

    private fun fail(message: String) {
        session?.close()
        session = null
        cancelIncomingFiles()
        mutableRemoteBattery.value = null
        clearPingStatus()
        quickActions.reset()
        mutableRemoteFeatures.value = defaultFeatureState()
        mutableFileTransfers.value = recoverInterruptedTransfers(mutableFileTransfers.value)
        refreshFileTransferSummary("File transfer interrupted")
        mutableState.value = PairingState.Failed(message)
        diagnostics.record("protocol", "session_failed", "rejected")
    }

    private fun cancelIncomingFiles() {
        val hadActiveTransfers = mutableFileTransfers.value.values.any(FileTransferState::active)
        incomingFiles.values.forEach(IncomingFileTransfer::cancel)
        incomingFiles.clear()
        outgoingFileJobs.values.forEach(Job::cancel)
        outgoingFileJobs.clear()
        pendingFileAccepts.values.forEach { it.complete(false) }
        pendingFileAccepts.clear()
        pendingFileCompletions.values.forEach { it.complete(false) }
        pendingFileCompletions.clear()
        mutableFileTransfers.value = recoverInterruptedTransfers(mutableFileTransfers.value)
        refreshFileTransferSummary("File transfer interrupted")
        if (hadActiveTransfers) diagnostics.record("transfer", "interrupted", "retry_available")
        if (mutableFileTransferStatus.value?.startsWith("Receiving ") == true) {
            mutableFileTransferStatus.value = "File transfer interrupted"
        }
    }

    private companion object {
        const val FILE_CHUNK_SIZE = 24 * 1024
        const val MAX_FILE_SIZE = 10L * 1024 * 1024 * 1024
        const val MAX_NOTIFICATION_ICON_BASE64_LENGTH = 28 * 1024
        const val HEARTBEAT_INTERVAL_MILLIS = 10_000L
    }

    internal class Session(
        private val socket: Closeable,
        source: InputStream,
        sink: OutputStream,
        val invitationID: String?,
        val relay: RelayProfile?,
        val bluetooth: Boolean = socket is BluetoothSocket,
        private val elapsed: () -> Long = SystemClock::elapsedRealtime,
    ) {
        @Volatile var extendedRelay = false
            private set

        fun updateRelayAccess(acknowledged: Boolean): Boolean {
            val next = relay?.extended == true && acknowledged
            if (next == extendedRelay) return false
            extendedRelay = next
            return true
        }

        fun allowsRelayFeature(feature: BridgeyFeature): Boolean =
            feature in if (extendedRelay) BluetoothService.features else RelayProfile.features

        fun allowsRelayMessage(kind: String): Boolean =
            kind in if (extendedRelay) BluetoothService.kinds else RelayProfile.kinds

        val fileAcks = if (bluetooth) BluetoothFileAcks() else null
        private val callStatusEnabled = java.util.concurrent.atomic.AtomicBoolean(false)

        fun callStatusChanged(enabled: Boolean): Boolean =
            callStatusEnabled.getAndSet(enabled) != enabled

        suspend fun sendFileChunk(message: Message): Boolean =
            fileAcks?.sendChunk(message, ::send) ?: send(message)

        @Volatile var binaryFiles = false
        private val input = ProtocolReader(source)
        private val writer = BufferedWriter(OutputStreamWriter(sink, Charsets.UTF_8))
        var id = ""
        var returningPeer: String? = null
        var selection: NearbySelection? = null
        var peerName = "Device"
        @Volatile var channel: PrivateChannel? = null
        var localTag = ""
        var remoteTag: String? = null
        var remoteDeviceId = ""
        var remoteIdentityKey: String? = null
        var initiatedLocally = false
        var localEphemeralKey = ""
        var remoteEphemeralKey = ""
        var legacy07 = false
        private var legacyKey: KeyPair? = null
        @Volatile private var offer: HybridHandshake.Offer? = null

        fun sendOffer() {
            check(initiatedLocally && offer == null && channel == null)
            if (legacy07) {
                check(legacyKey == null && returningPeer != null && !bluetooth && relay == null && invitationID == null)
                val pair = Crypto.generateKeyPair()
                legacyKey = pair
                localEphemeralKey = java.util.Base64.getEncoder().encodeToString(Crypto.rawPublicKey(pair))
                check(send(Message("pairing.offer", id, publicKey = localEphemeralKey)))
                return
            }
            val pending = HybridHandshake.Offer()
            offer = pending
            localEphemeralKey = pending.wire
            check(send(Message("pairing.offer", id, publicKey = pending.wire)))
        }

        fun acceptShare(wire: String) {
            check(channel == null)
            val material = if (legacy07) {
                check(initiatedLocally)
                val pair = checkNotNull(legacyKey)
                legacyKey = null
                Legacy07.pairingMaterial(pair, wire, id)
            } else if (initiatedLocally) {
                val pending = checkNotNull(offer)
                offer = null
                pending.finish(wire, id)
            } else {
                val response = HybridHandshake.respond(wire, id)
                localEphemeralKey = response.wire
                check(send(Message("pairing.answer", id, publicKey = response.wire)))
                response.material
            }
            remoteEphemeralKey = wire
            code = material.code
            pairingKey = material.key
            channel = PrivateChannel(material.key, initiator = initiatedLocally)
        }

        fun transcript(): ByteArray = if (legacy07) {
            listOf("bridgey-auth-v2", id, localTag, remoteTag!!, localEphemeralKey, remoteEphemeralKey)
                .joinToString("\u0000").toByteArray()
        } else if (initiatedLocally) {
            HybridHandshake.transcript(id, localTag, remoteTag!!, localEphemeralKey, remoteEphemeralKey)
        } else {
            HybridHandshake.transcript(id, remoteTag!!, localTag, remoteEphemeralKey, localEphemeralKey)
        }

        var code: String? = null
        var pairingKey: ByteArray? = null
        var localConfirmed = false
        var remoteConfirmed = false
        @Volatile var lastReceivedAtMillis = elapsed()
        @Volatile var heartbeatSupported = false
        private val seenMessageIds = LinkedHashSet<String>()

        fun readMessage(isCurrent: () -> Boolean = { true }): Message? {
            val line = input.readProtocolLine(
                if (relay == null) PrivateChannel.WIRE_LIMIT else RelayProfile.WIRE_LIMIT,
            ) ?: return null
            if (!isCurrent()) return null
            lastReceivedAtMillis = elapsed()
            channel?.let { return BlockFrame.decode(it.openBytes(line)) }
            val frame = relay?.open(line) ?: line
            require(frame.toByteArray().size <= MAX_PROTOCOL_FRAME_BYTES)
            return Message.decode(frame)
        }

        @Synchronized fun send(message: Message): Boolean {
            val result = runCatching {
                if (bluetooth && message.kind !in BluetoothService.kinds) return false
                if (relay != null && !allowsRelayMessage(message.kind)) return false
                val wire = if (message.block != null) {
                    requireNotNull(channel).sealBytes(BlockFrame.encode(message))
                } else channel?.seal(message.encode()) ?: run {
                    val frame = message.encode()
                    require(message.kind == "pairing.offer" || message.kind == "pairing.answer")
                    relay?.seal(frame) ?: frame
                }
                writer.write(wire)
                writer.newLine()
                writer.flush()
            }
            result.exceptionOrNull()?.let {
                android.util.Log.e("Bridgey", "TRANSPORT send failed")
            }
            return result.isSuccess
        }

        fun close() {
            runCatching { socket.close() }
            offer?.close()
            offer = null
        }

        val quickSequence = QuickRequestSequence()

        @Synchronized fun acceptMessageId(id: String): Boolean {
            if (!seenMessageIds.add(id)) return false
            while (seenMessageIds.size > 256) seenMessageIds.remove(seenMessageIds.first())
            return true
        }
    }
}

private class TransferProgress(private val totalBytes: Long) {
    private var lastUpdateAt = SystemClock.elapsedRealtime()
    private var lastBytes = 0L
    private var smoothedBytesPerSecond = 0.0

    fun status(transferred: Long, force: Boolean = false): String? {
        val now = SystemClock.elapsedRealtime()
        val elapsedMs = now - lastUpdateAt
        if (!force && elapsedMs < 250 && transferred < totalBytes) return null
        if (elapsedMs > 0) {
            val sample = (transferred - lastBytes).coerceAtLeast(0) * 1000.0 / elapsedMs
            smoothedBytesPerSecond = if (smoothedBytesPerSecond == 0.0) sample else smoothedBytesPerSecond * 0.7 + sample * 0.3
        }
        lastUpdateAt = now
        lastBytes = transferred
        val percent = if (totalBytes == 0L) 100 else ((transferred * 100) / totalBytes).coerceIn(0, 100)
        val remaining = (totalBytes - transferred).coerceAtLeast(0)
        val eta = if (smoothedBytesPerSecond >= 1 && remaining > 0) formatDuration((remaining / smoothedBytesPerSecond).toLong()) else "calculating…"
        return "$percent% · ${formatBytes(transferred)} / ${formatBytes(totalBytes)} · ${formatBytes(smoothedBytesPerSecond.toLong())}/s · $eta left"
    }

    private fun formatBytes(bytes: Long): String {
        if (bytes < 1024) return "$bytes B"
        val units = arrayOf("KB", "MB", "GB", "TB")
        var value = bytes.toDouble()
        var unit = -1
        while (value >= 1024 && unit < units.lastIndex) {
            value /= 1024
            unit++
        }
        return if (value >= 10) "%.0f %s".format(java.util.Locale.US, value, units[unit])
        else "%.1f %s".format(java.util.Locale.US, value, units[unit])
    }

    private fun formatDuration(seconds: Long): String = when {
        seconds < 1 -> "<1 sec"
        seconds < 60 -> "$seconds sec"
        seconds < 3600 -> "${seconds / 60} min ${seconds % 60} sec"
        else -> "${seconds / 3600} h ${(seconds % 3600) / 60} min"
    }
}

@android.annotation.TargetApi(Build.VERSION_CODES.Q)
private class IncomingFileTransfer(
    private val context: Context,
    val transferId: String,
    offeredName: String,
    val mimeType: String,
    val expectedSize: Long,
    private val expectedHash: String,
) {
    val displayName = sanitize(offeredName)
    val progress = TransferProgress(expectedSize)
    private val resolver = context.contentResolver
    private val uri: Uri
    private val output: OutputStream
    private val digest = MessageDigest.getInstance("SHA-256")
    var receivedSize = 0L
        private set
    private var nextSequence = 0L

    init {
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, displayName)
            put(MediaStore.Downloads.MIME_TYPE, mimeType.take(255))
            put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/Bridgey")
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: error("Could not allocate download")
        output = resolver.openOutputStream(uri, "w") ?: run {
            resolver.delete(uri, null, null)
            error("Could not open download")
        }
    }

    @Synchronized fun append(bytes: ByteArray, sequence: Long) {
        check(sequence == nextSequence)
        check(bytes.size in 1..BlockFrame.MAX_BYTES)
        check(receivedSize + bytes.size <= expectedSize)
        output.write(bytes)
        digest.update(bytes)
        receivedSize += bytes.size
        nextSequence++
    }

    @Synchronized fun finish(completionHash: String): Uri? {
        output.flush()
        output.close()
        val actual = Base64.encodeToString(digest.digest(), Base64.NO_WRAP)
        if (receivedSize != expectedSize || completionHash != expectedHash || actual != expectedHash) {
            resolver.delete(uri, null, null)
            return null
        }
        resolver.update(uri, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
        return uri
    }

    @Synchronized fun cancel() {
        runCatching { output.close() }
        resolver.delete(uri, null, null)
    }

    private fun sanitize(name: String): String {
        val leaf = name.substringAfterLast('/').substringAfterLast('\\')
            .replace(Regex("[\\u0000-\\u001f:]"), "_")
            .take(255)
        return leaf.ifBlank { "file" }
    }
}

internal data class Message(
    val kind: String,
    val sessionId: String,
    val deviceId: String? = null,
    val deviceName: String? = null,
    val publicKey: String? = null,
    val identityKey: String? = null,
    val proof: String? = null,
    val signature: String? = null,
    val messageId: String? = null,
    val nonce: String? = null,
    val ciphertext: String? = null,
    val transferId: String? = null,
    val sequence: Long? = null,
    val manualPairing: Boolean = false,
    val block: ByteArray? = null,
    val touch: String? = null,
) {
    fun encode(): String = JSONObject().apply {
        put("kind", kind)
        put("sessionId", sessionId)
        deviceId?.let { put("deviceId", it) }
        deviceName?.let { put("deviceName", it) }
        publicKey?.let { put("publicKey", it) }
        identityKey?.let { put("identityKey", it) }
        proof?.let { put("proof", it) }
        signature?.let { put("signature", it) }
        messageId?.let { put("messageId", it) }
        nonce?.let { put("nonce", it) }
        ciphertext?.let { put("ciphertext", it) }
        transferId?.let { put("transferId", it) }
        touch?.let { put("touch", it) }
        sequence?.let { put("sequence", it) }
        if (manualPairing) put("manualPairing", true)
    }.toString()

    companion object {
        fun decode(value: String): Message = JSONObject(value).let {
            Message(
                kind = it.getString("kind"),
                sessionId = it.getString("sessionId"),
                deviceId = it.optString("deviceId").takeIf(String::isNotEmpty),
                deviceName = it.optString("deviceName").takeIf(String::isNotEmpty),
                publicKey = it.optString("publicKey").takeIf(String::isNotEmpty),
                identityKey = it.optString("identityKey").takeIf(String::isNotEmpty),
                proof = it.optString("proof").takeIf(String::isNotEmpty),
                signature = it.optString("signature").takeIf(String::isNotEmpty),
                messageId = it.optString("messageId").takeIf(String::isNotEmpty),
                nonce = it.optString("nonce").takeIf(String::isNotEmpty),
                ciphertext = it.optString("ciphertext").takeIf(String::isNotEmpty),
                transferId = it.optString("transferId").takeIf(String::isNotEmpty),
                touch = it.opt("touch") as? String,
                manualPairing = it.optBoolean("manualPairing", false),
                sequence = if (it.has("sequence")) it.getLong("sequence") else null,
            )
        }
    }
}

internal object Crypto {
    data class PairingMaterial(val code: String, val key: ByteArray)
    data class EncryptedPayload(val nonce: String, val ciphertext: String)

    fun generateKeyPair(): KeyPair = KeyPairGenerator.getInstance("EC").apply {
        initialize(ECGenParameterSpec("secp256r1"))
    }.generateKeyPair()

    fun rawPublicKey(pair: KeyPair): ByteArray {
        val public = pair.public as java.security.interfaces.ECPublicKey
        return byteArrayOf(4) + fixed(public.w.affineX) + fixed(public.w.affineY)
    }

    fun confirmationProof(key: ByteArray, sessionId: String, deviceId: String, identityKey: String): String {
        val data = "bridgey-confirm-v1\u0000$sessionId\u0000$deviceId\u0000$identityKey".toByteArray()
        val proof = Mac.getInstance("HmacSHA256").apply {
            init(SecretKeySpec(key, "HmacSHA256"))
        }.doFinal(data)
        return java.util.Base64.getEncoder().encodeToString(proof)
    }

    fun verifyConfirmationProof(
        key: ByteArray,
        sessionId: String,
        deviceId: String,
        identityKey: String,
        proof: String,
    ): Boolean = runCatching {
        MessageDigest.isEqual(
            java.util.Base64.getDecoder().decode(proof),
            java.util.Base64.getDecoder().decode(confirmationProof(key, sessionId, deviceId, identityKey)),
        )
    }.getOrDefault(false)

    fun encrypt(key: ByteArray, plaintext: ByteArray): EncryptedPayload {
        val nonce = ByteArray(12).also(SecureRandom()::nextBytes)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        }
        return EncryptedPayload(
            java.util.Base64.getEncoder().encodeToString(nonce),
            java.util.Base64.getEncoder().encodeToString(cipher.doFinal(plaintext)),
        )
    }

    fun decrypt(key: ByteArray, nonce: String, ciphertext: String): ByteArray? = runCatching {
        Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(
                Cipher.DECRYPT_MODE,
                SecretKeySpec(key, "AES"),
                GCMParameterSpec(128, java.util.Base64.getDecoder().decode(nonce)),
            )
        }.doFinal(java.util.Base64.getDecoder().decode(ciphertext))
    }.getOrNull()

    fun verifySignature(identityKey: String, data: ByteArray, signature: String): Boolean = runCatching {
        Signature.getInstance("SHA256withECDSA").apply {
            initVerify(decodePublicKey(java.util.Base64.getDecoder().decode(identityKey)))
            update(data)
        }.verify(java.util.Base64.getDecoder().decode(signature))
    }.getOrDefault(false)

    fun decodePublicKey(raw: ByteArray): java.security.PublicKey {
        require(raw.size == 65 && raw[0] == 4.toByte())
        val parameters = AlgorithmParameters.getInstance("EC").apply {
            init(ECGenParameterSpec("secp256r1"))
        }.getParameterSpec(ECParameterSpec::class.java)
        val point = ECPoint(BigInteger(1, raw.copyOfRange(1, 33)), BigInteger(1, raw.copyOfRange(33, 65)))
        return KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(point, parameters))
    }

    private fun fixed(value: BigInteger): ByteArray {
        val raw = value.toByteArray()
        return when {
            raw.size == 32 -> raw
            raw.size > 32 -> raw.copyOfRange(raw.size - 32, raw.size)
            else -> ByteArray(32 - raw.size) + raw
        }
    }
}

private class AndroidIdentity(context: Context) {
    private val alias = "bridgey.identity.p256.v1"
    private val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }

    init {
        if (!store.containsAlias(alias)) {
            KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, "AndroidKeyStore").apply {
                initialize(
                    KeyGenParameterSpec.Builder(
                        alias,
                        KeyProperties.PURPOSE_SIGN or KeyProperties.PURPOSE_VERIFY,
                    )
                        .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
                        .setDigests(KeyProperties.DIGEST_SHA256)
                        .build(),
                )
            }.generateKeyPair()
        }
    }

    fun publicKey(): String {
        val public = store.getCertificate(alias).publicKey as java.security.interfaces.ECPublicKey
        val raw = byteArrayOf(4) + fixed(public.w.affineX) + fixed(public.w.affineY)
        return Base64.encodeToString(raw, Base64.NO_WRAP)
    }

    fun sign(data: ByteArray): String {
        val privateKey = store.getKey(alias, null) as java.security.PrivateKey
        val signature = Signature.getInstance("SHA256withECDSA").apply {
            initSign(privateKey)
            update(data)
        }.sign()
        return Base64.encodeToString(signature, Base64.NO_WRAP)
    }

    private fun fixed(value: BigInteger): ByteArray {
        val raw = value.toByteArray()
        return when {
            raw.size == 32 -> raw
            raw.size > 32 -> raw.copyOfRange(raw.size - 32, raw.size)
            else -> ByteArray(32 - raw.size) + raw
        }
    }
}

private class AndroidTrustRegistry(context: Context) {
    private val preferences = context.getSharedPreferences("bridgey.trust", Context.MODE_PRIVATE)
    private val mutableIds = MutableStateFlow(loadIds())
    val trustedDeviceIds: StateFlow<Set<String>> = mutableIds.asStateFlow()
    private val mutableDevices = MutableStateFlow(loadDevices())
    val trustedDevices: StateFlow<List<TrustedDevice>> = mutableDevices.asStateFlow()

    fun save(deviceId: String, name: String, identityKey: String) {
        preferences.edit()
            .putString("peer.$deviceId.name", name)
            .putString("peer.$deviceId.identityKey", identityKey)
            .apply()
        mutableDevices.value = loadDevices()
        mutableIds.value = loadIds()
    }

    fun remove(deviceId: String) {
        preferences.edit()
            .remove("peer.$deviceId.name")
            .remove("peer.$deviceId.identityKey")
            .apply()
        mutableDevices.value = loadDevices()
        mutableIds.value = loadIds()
    }

    fun identityKey(deviceId: String): String? = preferences.getString("peer.$deviceId.identityKey", null)

    private fun loadIds(): Set<String> = preferences.all.keys
        .asSequence()
        .filter { it.startsWith("peer.") && it.endsWith(".identityKey") }
        .map { it.removePrefix("peer.").removeSuffix(".identityKey") }
        .toSet()

    private fun loadDevices(): List<TrustedDevice> = loadIds().map { id ->
        TrustedDevice(id, preferences.getString("peer.$id.name", null) ?: "Unknown device")
    }.sortedBy { it.name.lowercase() }
}
