package dev.bridgey.android

import android.Manifest
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import android.app.NotificationManager
import android.content.ClipData
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import androidx.activity.ComponentActivity
import android.view.KeyEvent
import androidx.compose.material3.Slider
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Switch
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.TopAppBarDefaults
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.core.content.FileProvider
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import dev.bridgey.core.discovery.DiscoveredPeer
import dev.bridgey.core.discovery.NsdDiscoveryService
import java.io.File

private val BridgeyPurple = Color(0xFF6046B6)
private val BridgeyPurpleDark = Color(0xFFD0BCFF)
private val BridgeyLightScheme = lightColorScheme(
    primary = BridgeyPurple,
    onPrimary = Color.White,
    primaryContainer = Color(0xFFE9DDFF),
    onPrimaryContainer = Color(0xFF24105A),
    secondaryContainer = Color(0xFFE8E2F1),
    surface = Color(0xFFFFFBFF),
    surfaceVariant = Color(0xFFF2EDF5),
    background = Color(0xFFFAF8FF),
)
private val BridgeyDarkScheme = darkColorScheme(
    primary = BridgeyPurpleDark,
    primaryContainer = Color(0xFF493092),
    secondaryContainer = Color(0xFF49454F),
)

private enum class PermissionPrompt {
    BridgeyNotifications,
    NotificationForwarding,
    CallControls,
    DirectCalls,
}

private data class SharedContent(
    val text: String? = null,
    val files: List<Uri> = emptyList(),
)

class MainActivity : ComponentActivity() {
    override fun attachBaseContext(newBase: android.content.Context) {
        super.attachBaseContext(newBase.withBridgeyLanguage())
    }

    private lateinit var discovery: NsdDiscoveryService
    private lateinit var pairing: PairingCoordinator
    private lateinit var bridgeySettings: BridgeySettings
    private var notificationAccessEnabled by mutableStateOf(false)
    private var appNotificationsEnabled by mutableStateOf(false)
    private var sharedContent by mutableStateOf<SharedContent?>(null)
    private var showOnboarding by mutableStateOf(false)
    private val notificationPermissionLauncher = registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        refreshPermissionState()
    }
    private val controlsLauncher = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        bridgeySettings.setCallControlsEnabled(hasCallControlPermissions())
    }
    private val directDialLauncher = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        bridgeySettings.setDirectCallsEnabled(granted)
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        val handler = VolumeKeyRouter.handler
        if (handler == null || !isVolumeKey(keyCode)) return super.onKeyDown(keyCode, event)
        if (event.repeatCount == 0) handler(keyCode == KeyEvent.KEYCODE_VOLUME_UP)
        return true
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean =
        if (VolumeKeyRouter.handler != null && isVolumeKey(keyCode)) true else super.onKeyUp(keyCode, event)

    private fun isVolumeKey(keyCode: Int) = keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val bridgey = application as BridgeyApplication
        if (!bridgey.isPrimaryUser) {
            setContent { BridgeyTheme { UnsupportedProfile() } }
            return
        }
        bridgey.enableBridgey()
        showOnboarding = !getSharedPreferences("bridgey_onboarding", MODE_PRIVATE)
            .getBoolean("completed", false)
        pairing = bridgey.pairing
        discovery = bridgey.discovery
        bridgeySettings = bridgey.settings
        sharedContent = intent.toSharedContent()
        startForegroundService(Intent(this, BridgeyConnectionService::class.java))
        setContent {
            BridgeyTheme {
                BridgeyApp(
                    discovery = discovery,
                    pairing = pairing,
                    settings = bridgey.settings,
                    remoteInput = bridgey.remoteInput,
                    onDeviceNameChanged = bridgey::updateDeviceName,
                    appNotificationsEnabled = appNotificationsEnabled,
                    notificationAccessEnabled = notificationAccessEnabled,
                    onTurnOff = {
                        startService(Intent(this, BridgeyConnectionService::class.java).setAction(BridgeyConnectionService.ACTION_TURN_OFF))
                        finishAndRemoveTask()
                    },
                    onRequestAppNotifications = ::requestAppNotifications,
                    onOpenAppNotificationSettings = ::openAppNotificationSettings,
                    onOpenNotificationAccessSettings = {
                        startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS))
                    },
                    onRequestCallControls = { controlsLauncher.launch(callControlPermissions) },
                    onRequestDirectCalls = { directDialLauncher.launch(Manifest.permission.CALL_PHONE) },
                    onExportDiagnostics = ::exportDiagnostics,
                    sharedContent = sharedContent,
                    onSharedContentHandled = ::clearSharedContent,
                    showOnboarding = showOnboarding,
                    onOnboardingComplete = {
                        getSharedPreferences("bridgey_onboarding", MODE_PRIVATE)
                            .edit().putBoolean("completed", true).apply()
                        showOnboarding = false
                    },
                )
            }
        }
    }

    override fun onResume() {
        super.onResume()
        (application as BridgeyApplication).mainVisible.value = true
        refreshPermissionState()
    }

    override fun onPause() {
        (application as BridgeyApplication).mainVisible.value = false
        super.onPause()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        sharedContent = intent.toSharedContent()
    }

    private fun Intent.toSharedContent(): SharedContent? {
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return null

        val streams = when (action) {
            Intent.ACTION_SEND_MULTIPLE -> streamUris()
            else -> listOfNotNull(streamUri())
        }.distinct()
        val sharedText = getCharSequenceExtra(Intent.EXTRA_TEXT)
            ?.toString()
            ?.takeIf { it.isNotBlank() && streams.isEmpty() }
        return SharedContent(text = sharedText, files = streams)
            .takeIf { it.text != null || it.files.isNotEmpty() }
    }

    @Suppress("DEPRECATION")
    private fun Intent.streamUri(): Uri? =
        if (Build.VERSION.SDK_INT >= 33) getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        else getParcelableExtra(Intent.EXTRA_STREAM)

    @Suppress("DEPRECATION")
    private fun Intent.streamUris(): List<Uri> =
        if (Build.VERSION.SDK_INT >= 33) {
            getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
        } else {
            getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
        }

    private fun refreshPermissionState() {
        appNotificationsEnabled = getSystemService(NotificationManager::class.java).areNotificationsEnabled()
        notificationAccessEnabled = NotificationAccess.isEnabled(this)
        if (!::bridgeySettings.isInitialized) return
        val calls = bridgeySettings.state.value.calls
        if (calls.controls && !hasCallControlPermissions()) {
            bridgeySettings.setCallControlsEnabled(false)
            BridgeyNotificationListenerService.callPermissionsChanged()
        }
        if (calls.directDial && checkSelfPermission(Manifest.permission.CALL_PHONE) != PackageManager.PERMISSION_GRANTED) {
            bridgeySettings.setDirectCallsEnabled(false)
        }
    }

    private fun clearSharedContent() {
        sharedContent = null
        // Prevent a handled share intent from being replayed after configuration changes.
        setIntent(Intent(this, MainActivity::class.java))
    }

    private fun requestAppNotifications() {
        if (Build.VERSION.SDK_INT >= 33 && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
        } else {
            openAppNotificationSettings()
        }
    }

    private fun openAppNotificationSettings() {
        startActivity(
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName),
        )
    }

    private fun exportDiagnostics() {
        val report = pairing.diagnosticsReport()
        val diagnosticsDirectory = File(cacheDir, "diagnostics")
        val reportFile = runCatching {
            check(diagnosticsDirectory.exists() || diagnosticsDirectory.mkdirs())
            File(diagnosticsDirectory, "Bridgey-Diagnostics.json").apply {
                writeText(report, Charsets.UTF_8)
            }
        }.getOrElse {
            android.widget.Toast.makeText(this, getString(R.string.diag_error), android.widget.Toast.LENGTH_LONG).show()
            return
        }
        val reportUri = FileProvider.getUriForFile(
            this,
            "$packageName.fileprovider",
            reportFile,
        )
        startActivity(Intent.createChooser(
            Intent(Intent.ACTION_SEND).apply {
                type = "application/json"
                putExtra(Intent.EXTRA_SUBJECT, getString(R.string.diag_title))
                putExtra(Intent.EXTRA_STREAM, reportUri)
                clipData = ClipData.newUri(contentResolver, getString(R.string.diag_title), reportUri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            },
            getString(R.string.diag_export),
        ))
    }
}

@Composable
internal fun BridgeyTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = if (androidx.compose.foundation.isSystemInDarkTheme()) BridgeyDarkScheme else BridgeyLightScheme,
        content = content,
    )
}

@Composable
private fun UnsupportedProfile() = Surface(Modifier.fillMaxSize()) {
    Column(Modifier.padding(28.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Text("Bridgey", style = MaterialTheme.typography.headlineLarge, fontWeight = FontWeight.Bold)
        Text(stringResource(R.string.main_profile), style = MaterialTheme.typography.titleLarge)
        Text(stringResource(R.string.main_profile_hint), color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
@OptIn(ExperimentalMaterial3Api::class)
private fun BridgeyApp(
    remoteInput: RemoteInputController,
    discovery: NsdDiscoveryService,
    pairing: PairingCoordinator,
    settings: BridgeySettings,
    onDeviceNameChanged: (String) -> Unit,
    appNotificationsEnabled: Boolean,
    notificationAccessEnabled: Boolean,
    onTurnOff: () -> Unit,
    onRequestAppNotifications: () -> Unit,
    onOpenAppNotificationSettings: () -> Unit,
    onOpenNotificationAccessSettings: () -> Unit,
    onRequestCallControls: () -> Unit,
    onRequestDirectCalls: () -> Unit,
    onExportDiagnostics: () -> Unit,
    sharedContent: SharedContent?,
    onSharedContentHandled: () -> Unit,
    showOnboarding: Boolean,
    onOnboardingComplete: () -> Unit,
) {
    val rawPeers by discovery.peers.collectAsStateWithLifecycle()
    val pairingState by pairing.state.collectAsStateWithLifecycle()
    val trustedIds by pairing.trustedDeviceIds.collectAsStateWithLifecycle()
    val clipboardStatus by pairing.clipboardStatus.collectAsStateWithLifecycle()
    val fileTransfers by pairing.fileTransfers.collectAsStateWithLifecycle()
    val phoneRinging by pairing.phoneRinging.collectAsStateWithLifecycle()
    val macRinging by pairing.macRinging.collectAsStateWithLifecycle()
    val remoteBattery by pairing.remoteBattery.collectAsStateWithLifecycle()
    val pingStatus by pairing.pingStatus.collectAsStateWithLifecycle()
    val trustedDevices by pairing.trustedDevices.collectAsStateWithLifecycle()
    val peers = remember(rawPeers, trustedDevices) { rawPeers.mapNotNull(pairing::resolveNearby) }
    val relay by pairing.relay.collectAsStateWithLifecycle()
    val remoteFeatures by pairing.remoteFeatures.collectAsStateWithLifecycle()
    val settingsState by settings.state.collectAsStateWithLifecycle()
    var permissionPrompt by remember { mutableStateOf<PermissionPrompt?>(null) }
    var remoteDevice by remember { mutableStateOf<Pair<String, String>?>(null) }
    BackHandler(enabled = remoteDevice != null) { remoteDevice = null }
    var settingsPage by rememberSaveable { mutableStateOf<SettingsPage?>(null) }
    fun settingsBack() {
        settingsPage = if (settingsPage == SettingsPage.MAIN) null else SettingsPage.MAIN
    }
    BackHandler(enabled = settingsPage != null) { settingsBack() }

    Scaffold(
        containerColor = MaterialTheme.colorScheme.background,
        topBar = {
            TopAppBar(
                navigationIcon = {
                    if (settingsPage != null) {
                        ActionIcon(Icons.AutoMirrored.Rounded.ArrowBack, stringResource(R.string.settings_back)) { settingsBack() }
                    }
                },
                title = {
                    val current = settingsPage
                    if (current != null) {
                        Text(stringResource(current.title), style = MaterialTheme.typography.titleLarge,
                            maxLines = 1, overflow = TextOverflow.Ellipsis)
                    } else Column {
                        Text("Bridgey", fontWeight = FontWeight.Bold)
                        Text(stringResource(R.string.tagline), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                },
                actions = {
                    if (remoteDevice != null) {
                        ActionIcon(Icons.Rounded.Check, stringResource(R.string.done)) { remoteDevice = null }
                    } else if (settingsPage == null) {
                        ActionIcon(Icons.Rounded.Settings, stringResource(R.string.settings)) { settingsPage = SettingsPage.MAIN }
                    }
                },
                colors = TopAppBarDefaults.topAppBarColors(containerColor = Color.Transparent),
            )
        },
    ) { padding ->
        val remote = remoteDevice
        if (remote != null) {
            RemoteControlRoute(remote.first, remote.second, remoteInput, settingsState.remotePointerSpeed,
                settingsState.remoteVolumeKeys, Modifier.padding(padding))
        } else if (settingsPage != null) {
            SettingsScreen(
                page = requireNotNull(settingsPage),
                navigate = { settingsPage = it },
                onRemotePointerSpeedChanged = settings::setRemotePointerSpeed,
                onRemoteVolumeKeysChanged = settings::setRemoteVolumeKeys,
                state = settingsState,
                trustedDevices = trustedDevices,
                connectedDeviceId = (pairingState as? PairingState.Connected)?.deviceId,
                remoteFeatures = remoteFeatures,
                onDeviceNameChanged = onDeviceNameChanged,
                onGlobalFeatureChanged = { feature, enabled ->
                    settings.setGlobal(feature, enabled)
                    if (feature == BridgeyFeature.FIND_DEVICE && !enabled) pairing.stopFinding()
                    if (feature == BridgeyFeature.CALLS && !enabled) {
                        BridgeyNotificationListenerService.callPermissionsChanged()
                    }
                },
                onDeviceFeatureChanged = { deviceId, feature, enabled ->
                    settings.setForDevice(deviceId, feature, enabled)
                    if (
                        feature == BridgeyFeature.FIND_DEVICE && !enabled &&
                        (pairingState as? PairingState.Connected)?.deviceId == deviceId
                    ) pairing.stopFinding()
                },
                onNotificationApplicationChanged = { packageName, enabled ->
                    settings.setNotificationApplicationEnabled(packageName, enabled)
                    BridgeyNotificationListenerService.filterChanged(packageName, enabled)
                },
                onCallControlsChanged = { enabled ->
                    if (enabled) permissionPrompt = PermissionPrompt.CallControls
                    else {
                        settings.setCallControlsEnabled(false)
                        BridgeyNotificationListenerService.callPermissionsChanged()
                    }
                },
                onDirectCallsChanged = { enabled ->
                    if (enabled) permissionPrompt = PermissionPrompt.DirectCalls
                    else settings.setDirectCallsEnabled(false)
                },
                onForget = pairing::forget,
                relay = relay,
                onRemoveRelay = pairing::removeRelay,
                onRelayAccessChanged = pairing::setExtendedRelay,
                onExportDiagnostics = onExportDiagnostics,
                modifier = Modifier.padding(padding),
            )
        } else {
            DeviceScreen(
                onRemoteControl = { (pairingState as? PairingState.Connected)?.let { remoteDevice = it.deviceId to it.peerName } },
                peers = peers,
                trustedIds = trustedIds,
                pairingState = pairingState,
                clipboardStatus = clipboardStatus,
                fileTransfers = fileTransfers,
                phoneRinging = phoneRinging,
                macRinging = macRinging,
                remoteBattery = remoteBattery,
                pingStatus = pingStatus,
                enabledFeatures = BridgeyFeature.entries.associateWith { feature ->
                    settings.isEnabled(feature, (pairingState as? PairingState.Connected)?.deviceId) &&
                        remoteFeatures[feature] != false && pairing.isFeatureAvailable(feature)
                },
                pairing = pairing,
                appNotificationsEnabled = appNotificationsEnabled,
                notificationAccessEnabled = notificationAccessEnabled,
                onAppNotifications = {
                    if (appNotificationsEnabled) onOpenAppNotificationSettings()
                    else permissionPrompt = PermissionPrompt.BridgeyNotifications
                },
                onNotificationForwarding = {
                    if (notificationAccessEnabled) onOpenNotificationAccessSettings()
                    else permissionPrompt = PermissionPrompt.NotificationForwarding
                },
                onTurnOff = onTurnOff,
                modifier = Modifier.padding(padding),
            )
        }
    }

    // Keep approval and the viewer alive regardless of scroll position or settings navigation.
    val screenPeer = pairingState as? PairingState.Connected
    if (screenPeer != null && !showOnboarding) ScreenDialogs(pairing.screen, screenPeer.peerName)

    if (showOnboarding) {
        AlertDialog(
            onDismissRequest = {},
            title = { Text(stringResource(R.string.welcome_title)) },
            text = { Text(stringResource(R.string.welcome_body)) },
            confirmButton = {
                Button(onClick = onOnboardingComplete) {
                    Text(stringResource(R.string.welcome_continue))
                }
            },
        )
    }

    val relayOffer by pairing.relayOffer.collectAsStateWithLifecycle()
    relayOffer?.let { offer ->
        AlertDialog(
            onDismissRequest = { pairing.answerRelay(offer, false) },
            title = { Text(stringResource(R.string.relay_ask)) },
            text = { Text(stringResource(R.string.relay_explain, offer.profile.host)) },
            confirmButton = {
                Button(onClick = { pairing.answerRelay(offer, true) }) { Text(stringResource(R.string.relay_allow)) }
            },
            dismissButton = {
                TextButton(onClick = { pairing.answerRelay(offer, false) }) { Text(stringResource(R.string.cancel)) }
            },
        )
    }

    when (val state = pairingState) {
        is PairingState.Verification -> AlertDialog(
            onDismissRequest = pairing::cancel,
            title = { Text(stringResource(R.string.verify)) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    if (state.waitingForPeer) Text(stringResource(R.string.wait_match))
                    else Text(stringResource(R.string.match_prompt, state.peerName))
                    Text(state.code, style = MaterialTheme.typography.displayMedium, fontWeight = FontWeight.Bold)
                }
            },
            confirmButton = {
                if (!state.waitingForPeer) {
                    Button(onClick = { pairing.confirm(state) }) { Text(stringResource(R.string.match)) }
                }
            },
            dismissButton = { TextButton(onClick = pairing::cancel) { Text(stringResource(R.string.cancel)) } },
        )
        is PairingState.Failed -> AlertDialog(
            onDismissRequest = pairing::cancel,
            title = { Text(stringResource(R.string.failed)) },
            text = { Text(state.message) },
            confirmButton = { Button(onClick = pairing::cancel) { Text(stringResource(R.string.ok)) } },
        )
        else -> Unit
    }

    permissionPrompt?.let { prompt ->
        AlertDialog(
            onDismissRequest = { permissionPrompt = null },
            title = {
                Text(
                    when (prompt) {
                        PermissionPrompt.NotificationForwarding -> stringResource(R.string.ask_forward)
                        PermissionPrompt.CallControls -> stringResource(R.string.ask_calls)
                        PermissionPrompt.DirectCalls -> stringResource(R.string.ask_direct_calls)
                        PermissionPrompt.BridgeyNotifications -> stringResource(R.string.ask_notifications)
                    },
                )
            },
            text = {
                Text(
                    when (prompt) {
                        PermissionPrompt.NotificationForwarding -> stringResource(R.string.forward_explained)
                        PermissionPrompt.CallControls -> stringResource(R.string.calls_explained)
                        PermissionPrompt.DirectCalls -> stringResource(R.string.direct_calls_explained)
                        PermissionPrompt.BridgeyNotifications -> stringResource(R.string.notifications_explained)
                    },
                )
            },
            confirmButton = {
                Button(onClick = {
                    permissionPrompt = null
                    when (prompt) {
                        PermissionPrompt.NotificationForwarding -> onOpenNotificationAccessSettings()
                        PermissionPrompt.CallControls -> onRequestCallControls()
                        PermissionPrompt.DirectCalls -> onRequestDirectCalls()
                        PermissionPrompt.BridgeyNotifications -> onRequestAppNotifications()
                    }
                }) { Text(stringResource(R.string.proceed)) }
            },
            dismissButton = { TextButton(onClick = { permissionPrompt = null }) { Text(stringResource(R.string.later)) } },
        )
    }

    sharedContent?.let { content ->
        val isConnected = pairingState is PairingState.Connected
        val requiredFeature = if (content.files.isNotEmpty()) BridgeyFeature.FILES else BridgeyFeature.CLIPBOARD
        val featureAvailable = settings.isEnabled(
            requiredFeature,
            (pairingState as? PairingState.Connected)?.deviceId,
        ) && remoteFeatures[requiredFeature] != false && pairing.isFeatureAvailable(requiredFeature)
        val summary = when {
            content.files.size == 1 -> stringResource(R.string.share_file)
            content.files.isNotEmpty() -> stringResource(R.string.share_files, content.files.size)
            else -> stringResource(R.string.share_text)
        }
        AlertDialog(
            onDismissRequest = onSharedContentHandled,
            title = { Text(stringResource(R.string.share_title)) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(summary)
                    when {
                        !isConnected -> Text(
                            stringResource(R.string.waiting_mac),
                            color = MaterialTheme.colorScheme.error,
                        )
                        !featureAvailable -> Text(
                            stringResource(R.string.feature_off),
                            color = MaterialTheme.colorScheme.error,
                        )
                    }
                }
            },
            confirmButton = {
                Button(
                    enabled = isConnected && featureAvailable,
                    onClick = {
                        content.text?.let { pairing.sendText(it) }
                        content.files.forEach(pairing::sendFile)
                        onSharedContentHandled()
                    },
                ) { Text(stringResource(R.string.send)) }
            },
            dismissButton = {
                Row {
                    if (content.files.isEmpty() && content.text?.let(::validatedWebLink) != null &&
                        pairing.isFeatureAvailable(BridgeyFeature.LINKS)) {
                        TextButton(onClick = {
                            pairing.quickActions.sendLink(content.text.orEmpty())
                            onSharedContentHandled()
                        }) { Text(stringResource(R.string.send_as_link)) }
                    }
                    TextButton(onClick = onSharedContentHandled) { Text(stringResource(R.string.cancel)) }
                }
            },
        )
    }
}

@Composable
private fun SettingsScreen(
    page: SettingsPage,
    navigate: (SettingsPage) -> Unit,
    onRemotePointerSpeedChanged: (Int) -> Unit,
    onRemoteVolumeKeysChanged: (Boolean) -> Unit,
    state: BridgeySettingsState,
    trustedDevices: List<TrustedDevice>,
    connectedDeviceId: String?,
    remoteFeatures: Map<BridgeyFeature, Boolean>,
    onDeviceNameChanged: (String) -> Unit,
    onGlobalFeatureChanged: (BridgeyFeature, Boolean) -> Unit,
    onDeviceFeatureChanged: (String, BridgeyFeature, Boolean) -> Unit,
    onNotificationApplicationChanged: (String, Boolean) -> Unit,
    onCallControlsChanged: (Boolean) -> Unit,
    onDirectCallsChanged: (Boolean) -> Unit,
    onForget: (String) -> Unit,
    relay: RelayProfile?,
    onRemoveRelay: () -> Unit,
    onRelayAccessChanged: (RelayProfile, Boolean) -> Unit,
    onExportDiagnostics: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var editedName by rememberSaveable(state.deviceName) { mutableStateOf(state.deviceName) }
    val mainScroll = rememberLazyListState()
    if (page == SettingsPage.APPS) {
        NotificationAppsScreen(state, onNotificationApplicationChanged, modifier)
        return
    }
    if (page == SettingsPage.DEVICES) {
        LazyColumn(
            modifier = modifier.fillMaxSize(),
            contentPadding = PaddingValues(horizontal = 18.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            if (trustedDevices.isEmpty()) {
                item { Text(stringResource(R.string.no_paired), color = MaterialTheme.colorScheme.onSurfaceVariant) }
            }
            items(trustedDevices, key = { it.id }) { device ->
                Card(shape = RoundedCornerShape(20.dp), modifier = Modifier.fillMaxWidth()) {
                    Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(device.name, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                        Text(device.id.take(8), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Text(stringResource(R.string.peer_hint), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        BridgeyFeature.entries.forEach { feature ->
                            val globallyEnabled = state.globalFeatures[feature] != false
                            val disabledRemotely = device.id == connectedDeviceId && remoteFeatures[feature] == false
                            Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth()) {
                                Column(Modifier.weight(1f)) {
                                    Text(stringResource(feature.titleRes), color = if (globallyEnabled) MaterialTheme.colorScheme.onSurface else MaterialTheme.colorScheme.onSurfaceVariant)
                                    if (disabledRemotely) {
                                        Text(stringResource(R.string.off_peer, device.name), style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.tertiary)
                                    }
                                }
                                Switch(
                                    checked = globallyEnabled && state.deviceFeatures[device.id]?.get(feature) != false,
                                    enabled = globallyEnabled,
                                    onCheckedChange = { onDeviceFeatureChanged(device.id, feature, it) },
                                )
                            }
                        }
                        if (relay != null && relay.peer == device.id) {
                            RelayAccessSwitch(relay, state.calls.directDial, onRelayAccessChanged)
                            TextButton(onClick = onRemoveRelay) { Text(stringResource(R.string.relay_remove, relay.host)) }
                        }
                        TextButton(onClick = { onForget(device.id) }) { Text(stringResource(R.string.forget), color = MaterialTheme.colorScheme.error) }
                    }
                }
            }
        }
        return
    }
    LazyColumn(
        state = mainScroll,
        modifier = modifier.fillMaxSize(),
        contentPadding = PaddingValues(horizontal = 18.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        item { SettingsLinks(trustedDevices.size, navigate) }
        item { SectionTitle(stringResource(R.string.this_phone)) }
        item {
            Card(shape = RoundedCornerShape(20.dp), modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    OutlinedTextField(
                        value = editedName,
                        onValueChange = { editedName = it.take(64) },
                        label = { Text(stringResource(R.string.device_name)) },
                        singleLine = true,
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Button(
                        onClick = { onDeviceNameChanged(editedName) },
                        enabled = editedName.trim().isNotEmpty() && editedName.trim() != state.deviceName,
                    ) { Text(stringResource(R.string.save_name)) }
                }
            }
        }

        item { PrivacyPolicyLink() }
        item { UpdateCheck() }
        item { SectionTitle(stringResource(R.string.phone_features)) }
        item {
            Text(
                stringResource(R.string.features_hint),
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                style = MaterialTheme.typography.bodySmall,
            )
        }
        items(BridgeyFeature.entries, key = { it.key }) { feature ->
            FeatureToggle(
                title = stringResource(feature.titleRes),
                enabled = state.globalFeatures[feature] != false,
                onChanged = { onGlobalFeatureChanged(feature, it) },
            )
        }

        if (state.globalFeatures[BridgeyFeature.REMOTE_INPUT] == true) {
            item {
                RemoteControlSettingsCard(state.remotePointerSpeed, onRemotePointerSpeedChanged,
                    state.remoteVolumeKeys, onRemoteVolumeKeysChanged)
            }
        }
        if (state.globalFeatures[BridgeyFeature.CALLS] != false) {
            item {
                FeatureToggle(
                    title = stringResource(R.string.calls_controls),
                    hint = stringResource(R.string.call_hint),
                    enabled = state.calls.controls,
                    onChanged = onCallControlsChanged,
                )
            }
            item {
                FeatureToggle(
                    title = stringResource(R.string.direct_calls),
                    hint = stringResource(R.string.direct_call_hint),
                    enabled = state.calls.directDial,
                    onChanged = onDirectCallsChanged,
                )
            }
        }

        item { SectionTitle(stringResource(R.string.diagnostics)) }
        item {
            Card(shape = RoundedCornerShape(20.dp), modifier = Modifier.fillMaxWidth()) {
                Column(Modifier.padding(18.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(stringResource(R.string.export_hint), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    OutlinedButton(onClick = onExportDiagnostics) { Text(stringResource(R.string.share_diagnostics)) }
                }
            }
        }
        item { Spacer(Modifier.height(12.dp)) }
    }
}

@Composable
private fun PrivacyPolicyLink() {
    val section = when (val language = LocalConfiguration.current.locales[0].language) {
        "pt" -> "pt-BR"
        "ru", "de", "es", "fr", "hi" -> language
        else -> "en"
    }
    val url = "https://bridgey.ai/privacy/#$section"
    val handler = LocalUriHandler.current
    var showAddress by remember(url) { mutableStateOf(false) }
    Column {
        TextButton(onClick = {
            showAddress = try {
                handler.openUri(url)
                false
            } catch (_: IllegalArgumentException) {
                true
            } catch (_: SecurityException) {
                true
            }
        }) {
            Text(stringResource(R.string.privacy_policy))
        }
        if (showAddress) {
            Text(stringResource(R.string.no_browser), style = MaterialTheme.typography.bodySmall)
            SelectionContainer { Text(url) }
        }
    }
}

@Composable
private fun RelayAccessSwitch(profile: RelayProfile, directDial: Boolean, onChange: (RelayProfile, Boolean) -> Unit) {
    var confirming by remember(profile) { mutableStateOf(false) }
    FeatureToggle(
        title = stringResource(R.string.relay_extended),
        hint = stringResource(R.string.relay_extended_hint, profile.host),
        enabled = profile.extended,
        onChanged = { enabled ->
            if (enabled) confirming = true else onChange(profile, false)
        },
    )
    if (confirming) {
        AlertDialog(
            onDismissRequest = { confirming = false },
            title = { Text(stringResource(R.string.relay_extended)) },
            text = {
                Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(stringResource(R.string.relay_extended_explain, profile.host))
                    if (directDial) {
                        Text(stringResource(R.string.relay_extended_direct_warning), fontWeight = FontWeight.Medium)
                    }
                }
            },
            confirmButton = {
                Button(onClick = {
                    confirming = false
                    onChange(profile, true)
                }) { Text(stringResource(R.string.relay_extended_allow)) }
            },
            dismissButton = {
                TextButton(onClick = { confirming = false }) { Text(stringResource(R.string.cancel)) }
            },
        )
    }
}

@Composable
private fun FeatureToggle(title: String, enabled: Boolean, onChanged: (Boolean) -> Unit, hint: String? = null) {
    Card(shape = RoundedCornerShape(18.dp), modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(horizontal = 18.dp, vertical = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f).padding(end = 12.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Text(title, fontWeight = FontWeight.Medium)
                if (hint != null) {
                    Text(hint, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            Switch(checked = enabled, onCheckedChange = onChanged)
        }
    }
}

@Composable
private fun DeviceScreen(
    onRemoteControl: () -> Unit,
    peers: List<DiscoveredPeer>,
    trustedIds: Set<String>,
    pairingState: PairingState,
    clipboardStatus: String?,
    fileTransfers: Map<String, FileTransferState>,
    phoneRinging: Boolean,
    macRinging: Boolean,
    remoteBattery: RemoteBatteryStatus?,
    pingStatus: String?,
    enabledFeatures: Map<BridgeyFeature, Boolean>,
    pairing: PairingCoordinator,
    appNotificationsEnabled: Boolean,
    notificationAccessEnabled: Boolean,
    onAppNotifications: () -> Unit,
    onNotificationForwarding: () -> Unit,
    onTurnOff: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val bluetoothPermission = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        if (Build.VERSION.SDK_INT >= 31) pairing.connectBluetooth()
    }
    val scanner = rememberLauncherForActivityResult(ScanContract()) { scan ->
        scan.contents?.let(pairing::scanInvitation)
    }
    val prompt = stringResource(R.string.qr_prompt)
    val relay by pairing.relay.collectAsStateWithLifecycle()
    val extendedRelay by pairing.extendedRelay.collectAsStateWithLifecycle()
    val filePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri -> uri?.let(pairing::sendFile) }
    LazyColumn(
        modifier = modifier.fillMaxSize(),
        contentPadding = PaddingValues(horizontal = 18.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
    ) {
        val connected = pairingState as? PairingState.Connected
        if (connected != null) {
            item {
                ConnectedDeviceCard(
                    name = connected.peerName,
                    clipboardStatus = clipboardStatus,
                    phoneRinging = phoneRinging,
                    macRinging = macRinging,
                    remoteBattery = remoteBattery,
                    pingStatus = pingStatus,
                    clipboardEnabled = enabledFeatures[BridgeyFeature.CLIPBOARD] != false,
                    filesEnabled = enabledFeatures[BridgeyFeature.FILES] != false,
                    findEnabled = enabledFeatures[BridgeyFeature.FIND_DEVICE] != false,
                    pingEnabled = enabledFeatures[BridgeyFeature.PING] != false,
                    onClipboard = pairing::sendClipboard,
                    onFile = { filePicker.launch(arrayOf("*/*")) },
                    onRing = pairing::findMac,
                    onStopRing = pairing::stopFinding,
                    onPing = pairing::sendPing,
                )
            }
            item(key = "phone-screen-" + connected.deviceId) { ScreenControls(pairing.screen, connected.peerName) }
            if (enabledFeatures[BridgeyFeature.LINKS] == true || enabledFeatures[BridgeyFeature.MEDIA] == true) {
                item {
                    QuickActionsCard(pairing.quickActions, enabledFeatures[BridgeyFeature.LINKS] == true,
                        enabledFeatures[BridgeyFeature.MEDIA] == true)
                }
            }
        } else {
            item { DiscoveryHeader(pairingState, peers.isEmpty()) }
            if (pairingState == PairingState.Idle) {
                item {
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        QuickAction(R.drawable.ic_qr_scan, "QR", stringResource(R.string.scan_qr), Modifier.weight(1f)) {
                            scanner.launch(ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                                .setOrientationLocked(false).setBeepEnabled(false).setPrompt(prompt))
                        }
                        if (Build.VERSION.SDK_INT >= 31) {
                            val bluetooth = stringResource(R.string.bt_name)
                            QuickAction(R.drawable.ic_bluetooth, bluetooth, bluetooth, Modifier.weight(1f)) {
                                bluetoothPermission.launch(arrayOf(
                                    Manifest.permission.BLUETOOTH_SCAN, Manifest.permission.BLUETOOTH_CONNECT,
                                ))
                            }
                        }
                    }
                }
            } else if (pairingState == PairingState.Connecting("Bluetooth")) {
                item {
                    TextButton(onClick = pairing::cancelBluetooth) { Text(stringResource(R.string.cancel)) }
                }
            }
        }

        if (connected != null) {
            if (enabledFeatures[BridgeyFeature.REMOTE_INPUT] == true && !pairing.usingRelay && !pairing.usingBluetooth) {
                item {
                    OutlinedButton(onClick = onRemoteControl, modifier = Modifier.fillMaxWidth()) {
                        Text(stringResource(R.string.remote_entry_title))
                    }
                }
            }
            item {
                val host = relay?.host
                Text(
                    if (pairing.usingBluetooth) stringResource(R.string.bt_name)
                    else if (pairing.usingRelay && host != null) {
                        stringResource(if (extendedRelay) R.string.relay_extended_route else R.string.relay_route, host)
                    }
                    else if (pairing.using07) "LAN · 0.7" else stringResource(R.string.local_route),
                    style = MaterialTheme.typography.bodySmall,
                )
            }
        }

        if (fileTransfers.isNotEmpty()) {
            item {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    SectionTitle(stringResource(R.string.recent))
                    Spacer(Modifier.weight(1f))
                    if (fileTransfers.values.any { !it.active }) {
                        TextButton(onClick = pairing::clearTransferHistory) { Text(stringResource(R.string.clear)) }
                    }
                }
            }
            items(fileTransfers.values.sortedByDescending(FileTransferState::startedAtMillis), key = { it.id }) { transfer ->
                TransferCard(
                    transfer = transfer,
                    cancel = { pairing.cancelFileTransfer(transfer.id) },
                    retry = { pairing.retryFileTransfer(transfer.id) },
                )
            }
        }

        val visiblePeers = if (pairingState == PairingState.Idle) peers else emptyList()
        if (visiblePeers.isNotEmpty()) {
            item { SectionTitle(stringResource(R.string.nearby)) }
            items(visiblePeers, key = { it.key }) { peer ->
                PeerCard(peer, peer.deviceIdHint in trustedIds, pairing)
            }
        }

        item { SectionTitle(stringResource(R.string.services)) }
        item { Text(stringResource(R.string.tile_hint), style = MaterialTheme.typography.bodySmall) }
        item {
            ServiceCard(
                enabled = appNotificationsEnabled,
                title = stringResource(R.string.notifications),
                detail = if (appNotificationsEnabled) stringResource(R.string.notification_on) else stringResource(R.string.notification_off),
                action = if (appNotificationsEnabled) stringResource(R.string.manage) else stringResource(R.string.enable),
                onClick = onAppNotifications,
            )
        }
        if (enabledFeatures[BridgeyFeature.NOTIFICATIONS] != false) {
            item {
                ServiceCard(
                    enabled = notificationAccessEnabled,
                    title = stringResource(R.string.notification_forwarding),
                    detail = if (notificationAccessEnabled) stringResource(R.string.forwarding_on) else stringResource(R.string.forwarding_off),
                    action = if (notificationAccessEnabled) stringResource(R.string.manage) else stringResource(R.string.enable),
                    onClick = onNotificationForwarding,
                )
            }
        }

        if (connected != null && connected.deviceId in trustedIds) {
            item {
                TextButton(onClick = { pairing.forget(connected.deviceId) }, modifier = Modifier.fillMaxWidth()) {
                    Text(stringResource(R.string.forget_peer, connected.peerName))
                }
            }
        }
        item {
            OutlinedButton(onClick = onTurnOff, modifier = Modifier.fillMaxWidth(), colors = ButtonDefaults.outlinedButtonColors(contentColor = MaterialTheme.colorScheme.error)) {
                Text(stringResource(R.string.turn_off))
            }
        }
        item { Spacer(Modifier.height(12.dp)) }
    }
}

@Composable
private fun ConnectedDeviceCard(
    name: String,
    clipboardStatus: String?,
    phoneRinging: Boolean,
    macRinging: Boolean,
    remoteBattery: RemoteBatteryStatus?,
    pingStatus: String?,
    clipboardEnabled: Boolean,
    filesEnabled: Boolean,
    findEnabled: Boolean,
    pingEnabled: Boolean,
    onClipboard: () -> Unit,
    onFile: () -> Unit,
    onRing: () -> Unit,
    onStopRing: () -> Unit,
    onPing: () -> Unit,
) {
    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.primaryContainer),
        shape = RoundedCornerShape(28.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(16.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Surface(shape = RoundedCornerShape(16.dp), color = MaterialTheme.colorScheme.primary, modifier = Modifier.size(52.dp)) {
                    Box(contentAlignment = Alignment.Center) { Text("⌘", color = MaterialTheme.colorScheme.onPrimary, style = MaterialTheme.typography.headlineSmall) }
                }
                Column(Modifier.weight(1f)) {
                    Text(name, style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                        Box(Modifier.size(8.dp).background(Color(0xFF2EAD69), CircleShape))
                        Text(stringResource(R.string.connected), style = MaterialTheme.typography.bodyMedium, color = MaterialTheme.colorScheme.onPrimaryContainer.copy(alpha = .72f))
                    }
                    remoteBattery?.let { battery ->
                        Text(
                            stringResource(R.string.battery_mac, battery.level) +
                                if (battery.isCharging) " · " + stringResource(R.string.charging) else "",
                            style = MaterialTheme.typography.labelMedium,
                            color = MaterialTheme.colorScheme.onPrimaryContainer.copy(alpha = .72f),
                        )
                    }
                }
            }
            if (clipboardEnabled || filesEnabled) Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                if (clipboardEnabled) QuickAction(
                    R.drawable.ic_clipboard_send, stringResource(R.string.clipboard),
                    stringResource(R.string.send_clipboard), Modifier.weight(1f), onClipboard,
                )
                if (filesEnabled) QuickAction(
                    R.drawable.ic_file_send, stringResource(R.string.file),
                    stringResource(R.string.send_file_to_mac), Modifier.weight(1f), onFile,
                )
            }
            if (pingEnabled || findEnabled) Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                if (pingEnabled) QuickAction(
                    R.drawable.ic_ping, stringResource(R.string.ping),
                    stringResource(R.string.ping) + " Mac", Modifier.weight(1f), onPing,
                )
                if (findEnabled) {
                    val ringing = phoneRinging || macRinging
                    val label = stringResource(if (ringing) R.string.stop else R.string.ring)
                    val target = if (phoneRinging) stringResource(R.string.phone) else "Mac"
                    QuickAction(
                        if (ringing) R.drawable.ic_stop_sound else R.drawable.ic_ring,
                        label, "$label · $target", Modifier.weight(1f),
                        if (ringing) onStopRing else onRing,
                    )
                }
            }
            if (!clipboardEnabled && !filesEnabled && !findEnabled && !pingEnabled) {
                Text(stringResource(R.string.actions_off), style = MaterialTheme.typography.bodySmall)
            }
            clipboardStatus?.let { Text(it, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onPrimaryContainer.copy(alpha = .72f)) }
            pingStatus?.let { Text(it, style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onPrimaryContainer.copy(alpha = .72f)) }
        }
    }
}

@Composable
private fun QuickAction(
    @androidx.annotation.DrawableRes icon: Int,
    title: String,
    description: String,
    modifier: Modifier,
    action: () -> Unit,
) {
    ActionHint(description, modifier) {
        Surface(
            onClick = action,
            modifier = Modifier.fillMaxWidth(),
            shape = RoundedCornerShape(18.dp),
            color = MaterialTheme.colorScheme.surface,
            border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        ) {
            Row(
                modifier = Modifier.heightIn(min = 52.dp).padding(horizontal = 10.dp, vertical = 8.dp)
                    .clearAndSetSemantics { contentDescription = description },
                horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(painterResource(icon), contentDescription = null, modifier = Modifier.size(22.dp),
                    tint = MaterialTheme.colorScheme.primary)
                Text(title, fontWeight = FontWeight.SemiBold, style = MaterialTheme.typography.labelLarge)
            }
        }
    }
}

@Composable
private fun DiscoveryHeader(state: PairingState, empty: Boolean) {
    Card(colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceVariant), shape = RoundedCornerShape(24.dp), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(20.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(if (state is PairingState.Connecting) stringResource(R.string.connecting) else stringResource(R.string.looking), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.SemiBold)
            val help = when {
                state == PairingState.Connecting("Bluetooth") -> R.string.bt_wait
                empty -> R.string.same_network
                else -> R.string.choose_peer
            }
            Text(stringResource(help), color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
private fun PeerCard(peer: DiscoveredPeer, trusted: Boolean, pairing: PairingCoordinator) {
    var confirm07 by remember(peer) { mutableStateOf(false) }
    if (confirm07) androidx.compose.material3.AlertDialog(
        onDismissRequest = { confirm07 = false },
        title = { Text(peer.deviceNameHint + " · 0.7") },
        text = { Text(stringResource(R.string.legacy_warning)) },
        confirmButton = { TextButton(onClick = {
            confirm07 = false
            pairing.selectNearby(peer, allow07 = true)
        }) { Text(stringResource(R.string.legacy_connect)) } },
        dismissButton = { TextButton(onClick = { confirm07 = false }) { Text(stringResource(R.string.cancel)) } },
    )
    Card(onClick = { if (peer.protocolVersionHint == 2) confirm07 = true else pairing.selectNearby(peer) }, shape = RoundedCornerShape(20.dp), modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(18.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(peer.deviceNameHint + if (peer.protocolVersionHint == 2) " · 0.7" else "", fontWeight = FontWeight.SemiBold)
                Text(if (trusted) stringResource(R.string.tap_reconnect) else stringResource(R.string.tap_pair), style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Text("›", style = MaterialTheme.typography.headlineSmall, color = MaterialTheme.colorScheme.primary)
        }
    }
}

@Composable
private fun TransferCard(transfer: FileTransferState, cancel: () -> Unit, retry: () -> Unit) {
    Card(shape = RoundedCornerShape(20.dp), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Column(Modifier.weight(1f)) {
                    Text(transfer.name, fontWeight = FontWeight.Medium, maxLines = 1)
                    Text(
                        compactTransferStatus(transfer),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 2,
                    )
                }
                when {
                    transfer.active -> ActionIcon(Icons.Rounded.Close, stringResource(R.string.cancel_file), cancel)
                    transfer.retryable -> ActionIcon(Icons.Rounded.Refresh, stringResource(R.string.retry), retry)
                }
            }
            val percent = transfer.progressPercent
            if (percent != null) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    androidx.compose.material3.LinearProgressIndicator(
                        progress = { percent / 100f },
                        modifier = Modifier.weight(1f).height(6.dp),
                        strokeCap = androidx.compose.ui.graphics.StrokeCap.Round,
                    )
                    Text("$percent%", style = MaterialTheme.typography.labelMedium, fontWeight = FontWeight.SemiBold)
                }
            } else if (transfer.active) {
                androidx.compose.material3.LinearProgressIndicator(modifier = Modifier.fillMaxWidth().height(6.dp))
            }
        }
    }
}

private fun compactTransferStatus(transfer: FileTransferState): String = transfer.status
    .substringAfter(": ", transfer.status)
    .replace(Regex("^(Sending|Receiving)\\s+${Regex.escape(transfer.name)}:?\\s*"), "")
    .ifBlank { if (transfer.active) "Preparing…" else transfer.status }

@Composable
private fun ServiceCard(enabled: Boolean, title: String, detail: String, action: String, onClick: () -> Unit) {
    Card(shape = RoundedCornerShape(20.dp), modifier = Modifier.fillMaxWidth()) {
        Row(Modifier.padding(18.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Box(Modifier.size(10.dp).background(if (enabled) Color(0xFF2EAD69) else MaterialTheme.colorScheme.outline, CircleShape))
            Column(Modifier.weight(1f)) {
                Text(title, fontWeight = FontWeight.Medium)
                Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            if (enabled) ActionIcon(Icons.Rounded.Settings, "$action · $title", onClick)
            else TextButton(onClick = onClick) { Text(action) }
        }
    }
}

@Composable
private fun SectionTitle(value: String) = Text(value, style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)

@Composable
private fun RemoteControlSettingsCard(
    pointerSpeed: Int,
    onPointerSpeedChanged: (Int) -> Unit,
    volumeKeys: Boolean,
    onVolumeKeysChanged: (Boolean) -> Unit,
) {
    val speedLabels = listOf(
        R.string.remote_speed_1, R.string.remote_speed_2, R.string.remote_speed_3, R.string.remote_speed_4, R.string.remote_speed_5,
    )
    Card(shape = RoundedCornerShape(18.dp), modifier = Modifier.fillMaxWidth()) {
        Column(Modifier.padding(horizontal = 18.dp, vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Text(stringResource(R.string.remote_settings_title), fontWeight = FontWeight.Medium)
            Text(
                stringResource(R.string.remote_settings_note),
                style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.remote_speed_title), modifier = Modifier.weight(1f))
                Text(
                    stringResource(speedLabels[(pointerSpeed - 1).coerceIn(speedLabels.indices)]),
                    style = MaterialTheme.typography.labelMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
            Slider(
                value = pointerSpeed.toFloat(),
                onValueChange = { onPointerSpeedChanged(Math.round(it)) },
                valueRange = REMOTE_POINTER_SPEEDS.first.toFloat()..REMOTE_POINTER_SPEEDS.last.toFloat(),
                steps = REMOTE_POINTER_SPEEDS.last - REMOTE_POINTER_SPEEDS.first - 1,
            )
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    Text(stringResource(R.string.remote_volume_keys_title))
                    Text(
                        stringResource(R.string.remote_volume_keys_detail),
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Switch(checked = volumeKeys, onCheckedChange = onVolumeKeysChanged)
            }
        }
    }
}
