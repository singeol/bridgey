package dev.bridgey.core.discovery

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.util.Log
import java.net.InetAddress
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

class NsdDiscoveryService(
    context: Context,
    private val identity: LocalDiscoveryIdentity,
    private val servicePort: Int = DEFAULT_PORT,
) : DiscoveryService {
    private val nsd = context.applicationContext.getSystemService(NsdManager::class.java)
    private val found = ConcurrentHashMap<String, DiscoveredPeer>()
    private val mutablePeers = MutableStateFlow<List<DiscoveredPeer>>(emptyList())
    override val peers: StateFlow<List<DiscoveredPeer>> = mutablePeers.asStateFlow()
    @Volatile private var running = false

    private var published: NsdManager.RegistrationListener? = null
    private fun listener() = object : NsdManager.RegistrationListener {
        override fun onServiceRegistered(info: NsdServiceInfo) {
            Log.i(TAG, "DISCOVERY service published")
        }
        override fun onRegistrationFailed(info: NsdServiceInfo, errorCode: Int) {
            Log.w(TAG, "DISCOVERY publish failed code=$errorCode")
        }
        override fun onServiceUnregistered(info: NsdServiceInfo) {
            Log.i(TAG, "DISCOVERY service unpublished")
        }
        override fun onUnregistrationFailed(info: NsdServiceInfo, errorCode: Int) {
            Log.w(TAG, "DISCOVERY unpublish failed code=$errorCode")
        }
    }

    private val discoveryListener = object : NsdManager.DiscoveryListener {
        override fun onDiscoveryStarted(type: String) {
            Log.i(TAG, "DISCOVERY browsing started")
        }
        override fun onDiscoveryStopped(type: String) {
            Log.i(TAG, "DISCOVERY browsing stopped")
        }
        override fun onStartDiscoveryFailed(type: String, errorCode: Int) {
            Log.w(TAG, "DISCOVERY browse start failed code=$errorCode")
            handler.post { stop() }
        }
        override fun onStopDiscoveryFailed(type: String, errorCode: Int) {
            Log.w(TAG, "DISCOVERY browse stop failed code=$errorCode")
        }
        override fun onServiceFound(info: NsdServiceInfo) {
            if (info.serviceName == registeredServiceName) return
            resolve(info)
        }
        override fun onServiceLost(info: NsdServiceInfo) {
            found.remove(info.serviceName)
            emitPeers()
            Log.i(TAG, "DISCOVERY peer lost")
        }
    }

    @Volatile private var registeredServiceName = ""
    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    private val rotate = Runnable {
        if (running) {
            unpublish()
            handler.postDelayed(republish, 500)
        }
    }
    private val republish = Runnable { if (running) publish() }

    @Synchronized
    override fun start() {
        if (running) return
        running = true
        publish()
        nsd.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, discoveryListener)
    }

    private fun unpublish() {
        val old = published ?: return
        published = null
        runCatching { nsd.unregisterService(old) }
    }

    private fun publish() {
        val alias = UUID.randomUUID().toString()
        registeredServiceName = "Bridgey-" + alias.take(8)
        val info = NsdServiceInfo().apply {
            serviceName = registeredServiceName
            serviceType = SERVICE_TYPE
            port = servicePort
            setAttribute("id", alias)
            setAttribute("name", "Android · " + alias.take(4))
            setAttribute("version", PROTOCOL_VERSION.toString())
            setAttribute("platform", "android")
            setAttribute("pairfp", identity.hint(alias))
        }
        val publication = listener()
        try {
            nsd.registerService(info, NsdManager.PROTOCOL_DNS_SD, publication)
            published = publication
        } catch (_: RuntimeException) {
            Log.w(TAG, "DISCOVERY registration unavailable")
            handler.postDelayed(republish, 30_000)
            return
        }
        handler.postDelayed(rotate, 15 * 60_000L)
    }

    @Synchronized
    override fun stop() {
        handler.removeCallbacks(rotate)
        handler.removeCallbacks(republish)
        if (!running) return
        running = false
        runCatching { nsd.stopServiceDiscovery(discoveryListener) }
        unpublish()
        found.clear()
        emitPeers()
    }

    @Suppress("DEPRECATION")
    private fun resolve(info: NsdServiceInfo) {
        val listener = object : NsdManager.ResolveListener {
            override fun onResolveFailed(serviceInfo: NsdServiceInfo, errorCode: Int) {
                Log.w(TAG, "DISCOVERY resolve failed code=$errorCode")
            }
            override fun onServiceResolved(serviceInfo: NsdServiceInfo) = accept(serviceInfo)
        }
        // The legacy resolver is retained as the minSdk-compatible path. Calls are
        // serialized by NsdManager on supported releases and discovery hints remain untrusted.
        nsd.resolveService(info, listener)
    }

    private fun accept(info: NsdServiceInfo) {
        val attributes = info.attributes.mapValues { it.value ?: byteArrayOf() }
        val parsed = DiscoveryTxtRecord.parse(info.serviceName, attributes)
        if (!running || parsed.protocolVersionHint !in listOf(2, PROTOCOL_VERSION) || parsed.platformHint != "macos" ||
            parsed.deviceIdHint == null || parsed.pairingFingerprint == null || info.port != DEFAULT_PORT) return
        val host = resolvedHost(info)
        found[parsed.key] = parsed.copy(host = host?.hostAddress, port = info.port.takeIf { it in 1..65535 })
        emitPeers()
        Log.i(TAG, "DISCOVERY peer discovered")
    }

    @Suppress("DEPRECATION")
    private fun resolvedHost(info: NsdServiceInfo): InetAddress? =
        if (Build.VERSION.SDK_INT >= 34) info.hostAddresses.firstOrNull() else info.host

    private fun emitPeers() {
        mutablePeers.value = found.values.sortedBy { it.deviceNameHint.lowercase() }
    }

    companion object {
        const val SERVICE_TYPE = "_bridgey._tcp."
        const val DEFAULT_PORT = 42_458
        const val PROTOCOL_VERSION = 3
        private const val TAG = "Bridgey"
    }
}

fun interface LocalDiscoveryIdentity { fun hint(alias: String): String }
