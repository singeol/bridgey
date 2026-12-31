package dev.bridgey.android

import android.bluetooth.BluetoothSocketException
import androidx.annotation.RequiresApi
import java.io.Closeable
import java.io.IOException
import java.net.SocketTimeoutException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive

private const val CONNECT_BUDGET_MS = 30_000L
private const val RETRY_DELAY_MS = 1_500L

internal data class BluetoothChannelFailure(val reason: String, val retryable: Boolean) {
    companion object {
        @RequiresApi(34)
        fun platform(code: Int): BluetoothChannelFailure {
            val transient = when (code) {
                BluetoothSocketException.L2CAP_ACL_FAILURE,
                BluetoothSocketException.L2CAP_NO_RESOURCES,
                BluetoothSocketException.L2CAP_TIMEOUT,
                BluetoothSocketException.SOCKET_CONNECTION_FAILURE -> true
                else -> false
            }
            return BluetoothChannelFailure("android_$code", transient)
        }

        // AOSP also reports a numeric socket status in a plain IOException.
        // Keep that namespace separate from BluetoothSocketException codes.
        private val socketStatus = Regex("""Connection failure, status: ([0-9]{1,5})""")
        fun io(error: IOException, bonded: Boolean): BluetoothChannelFailure {
            val status = error.message?.let { socketStatus.matchEntire(it) }?.groupValues?.get(1)
            // Never copy the exception text or retry first-time system pairing.
            return BluetoothChannelFailure(status?.let { "status_$it" } ?: "io", bonded)
        }
    }
}

// Scope the retry to opening one advertised endpoint. The caller retains
// the same device and PSM, but each attempt owns a fresh socket.
internal suspend fun <S : Closeable> withBluetoothChannel(
    isCurrent: () -> Boolean,
    create: () -> S,
    connect: (S, Long) -> Unit,
    classify: (IOException) -> BluetoothChannelFailure,
    report: (reason: String, retry: Boolean) -> Unit,
    now: () -> Long,
    pause: suspend (Long) -> Unit = { delay(it) },
    connected: (S) -> Unit,
) {
    val deadline = now() + CONNECT_BUDGET_MS
    repeat(2) { index ->
        currentCoroutineContext().ensureActive()
        if (!isCurrent()) return
        val remaining = deadline - now()
        if (remaining <= 0) throw SocketTimeoutException()
        create().use { socket ->
            try {
                connect(socket, remaining)
            } catch (failure: IOException) {
                currentCoroutineContext().ensureActive()
                if (!isCurrent()) return
                val error = classify(failure)
                val retry = index == 0 && error.retryable && deadline - now() > RETRY_DELAY_MS
                report(error.reason, retry)
                if (!retry) throw failure
                return@use
            }
            currentCoroutineContext().ensureActive()
            if (isCurrent()) connected(socket)
            return
        }
        pause(RETRY_DELAY_MS)
    }
}
