package dev.bridgey.android

import android.Manifest
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothSocket
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import android.os.ParcelUuid
import androidx.annotation.RequiresApi
import java.util.UUID
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeout

internal object BluetoothService {
    private const val PREFIX = "5a742910-3afe-4831-a8af-9a9dc401"
    val features = RelayProfile.features + BridgeyFeature.MEDIA
    val kinds = RelayProfile.kinds + setOf("quick.request", "quick.result", "media.state")

    fun port(uuid: UUID): Int? {
        val value = uuid.toString()
        if (!value.startsWith(PREFIX)) return null
        return value.takeLast(4).toInt(16).takeIf { it in 0x80..0xff }
    }

    @RequiresApi(31)
    suspend fun find(context: Context): BluetoothSocket {
        check(context.checkSelfPermission(Manifest.permission.BLUETOOTH_SCAN) == PackageManager.PERMISSION_GRANTED)
        check(context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED)
        val adapter = checkNotNull(context.getSystemService(BluetoothManager::class.java)?.adapter)
        val scanner = checkNotNull(adapter.bluetoothLeScanner)
        val found = CompletableDeferred<Pair<ScanResult, Int>>()
        val callback = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) {
                val psm = result.scanRecord?.serviceUuids?.firstNotNullOfOrNull { port(it.uuid) } ?: return
                if (result.isConnectable) found.complete(result to psm)
            }
            override fun onScanFailed(errorCode: Int) {
                found.completeExceptionally(IllegalStateException("Bluetooth scan failed"))
            }
        }
        // The last two bytes carry the PSM. No device addresses are persisted.
        val filter = ScanFilter.Builder().setServiceUuid(
            ParcelUuid.fromString(PREFIX + "0000"),
            ParcelUuid.fromString("ffffffff-ffff-ffff-ffff-ffffffff0000"),
        ).build()
        val settings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY).build()
        val (device, psm) = try {
            scanner.startScan(listOf(filter), settings, callback)
            withTimeout(20_000) { found.await() }
        } finally {
            scanner.stopScan(callback)
        }
        return device.device.createL2capChannel(psm)
    }
}
