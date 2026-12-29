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
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull

internal object BluetoothService {
    private const val PREFIX = "5a742910-3afe-4831-a8af-9a9dc401"
    val features = RelayProfile.features + BridgeyFeature.MEDIA
    val kinds = RelayProfile.kinds + setOf("quick.request", "quick.result", "media.state")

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
