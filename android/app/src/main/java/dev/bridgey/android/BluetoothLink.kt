package dev.bridgey.android

import android.Manifest
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import androidx.annotation.RequiresApi
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull

internal object BluetoothService {
    private const val PREFIX = "5a742910-3afe-4831-a8af-9a9dc401"
    const val FILE_CHUNK_SIZE = 4 * 1024
    const val FILE_TIMEOUT_MS = 20_000L
    val features = setOf(
        BridgeyFeature.BATTERY, BridgeyFeature.CLIPBOARD, BridgeyFeature.PING, BridgeyFeature.MEDIA,
        BridgeyFeature.FILES, BridgeyFeature.FIND_DEVICE, BridgeyFeature.LINKS,
        BridgeyFeature.NOTIFICATIONS, BridgeyFeature.CALLS,
    )
    val kinds = RelayProfile.kinds + setOf(
        "quick.request", "quick.result", "media.state",
        "find.start", "find.stop", "find.started", "find.stopped",
        "notifications.post", "notifications.remove", "notifications.dismiss", "notifications.action",
        "calls.request", "calls.started", "calls.confirmation_required", "calls.rejected",
        "files.offer", "files.accept", "files.rejected", "files.chunk", "files.chunk.ack",
        "files.complete", "files.complete.ack", "files.cancel", "files.cancel.ack",
    )

    fun port(uuid: UUID): Int? {
        val value = uuid.toString()
        if (!value.startsWith(PREFIX)) return null
        return value.takeLast(4).toInt(16).takeIf { it in 0x80..0xff }
    }

    fun advertisedPort(connectable: Boolean, services: Sequence<UUID>): Int? =
        if (connectable) services.firstNotNullOfOrNull(::port) else null

    data class Peer(val device: BluetoothDevice, val psm: Int)

    @RequiresApi(31)
    suspend fun find(context: Context): Peer? {
        check(context.checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED)
        check(context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED)
        val adapter = checkNotNull(context.getSystemService(BluetoothManager::class.java)?.adapter)
        val scanner = checkNotNull(adapter.bluetoothLeScanner)
        val found = CompletableDeferred<Peer>()
        val callback = object : ScanCallback() {
            private fun consider(result: ScanResult) {
                if (found.isCompleted) return
                val services = result.scanRecord?.serviceUuids ?: return
                val psm = advertisedPort(result.isConnectable, services.asSequence().map { it.uuid }) ?: return
                found.complete(Peer(result.device, psm))
            }

            override fun onScanResult(callbackType: Int, result: ScanResult) {
                consider(result)
            }

            override fun onBatchScanResults(results: MutableList<ScanResult>) {
                results.forEach(::consider)
            }

            override fun onScanFailed(errorCode: Int) {
                if (found.completeExceptionally(IllegalStateException("Bluetooth scan failed"))) {
                    android.util.Log.w("Bridgey", "BLUETOOTH scan failed code=$errorCode")
                }
            }
        }
        // The UUID suffix varies with the Mac's PSM. Match it in the foreground
        // callback so discovery does not depend on controller UUID masking.
        val settings = ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
            .setLegacy(!adapter.isLeExtendedAdvertisingSupported)
            .build()
        return try {
            scanner.startScan(null, settings, callback)
            withTimeoutOrNull(20_000) { found.await() }
        } finally {
            found.cancel()
            scanner.stopScan(callback)
        }
    }
}

// Keep just one chunk per transfer in flight on a slow L2CAP link. Register
// before writing so that an immediate acknowledgement cannot be lost.
internal class BluetoothFileAcks(private val timeoutMs: Long = BluetoothService.FILE_TIMEOUT_MS) {
    private class Pending(val sequence: Long, val received: CompletableDeferred<Unit> = CompletableDeferred())
    private val pending = ConcurrentHashMap<String, Pending>()

    suspend fun sendChunk(chunk: Message, send: (Message) -> Boolean): Boolean {
        require(chunk.kind == "files.chunk")
        val id = requireNotNull(chunk.transferId)
        val wait = Pending(requireNotNull(chunk.sequence))
        check(pending.putIfAbsent(id, wait) == null)
        return try {
            send(chunk) && withTimeoutOrNull(timeoutMs) { wait.received.await() } != null
        } finally {
            pending.remove(id, wait)
        }
    }

    fun acknowledge(id: String?, sequence: Long?) {
        val wait = pending[id ?: return] ?: return
        if (sequence == wait.sequence) wait.received.complete(Unit)
    }
}
