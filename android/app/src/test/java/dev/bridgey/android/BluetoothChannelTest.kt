package dev.bridgey.android

import android.bluetooth.BluetoothSocketException
import java.io.Closeable
import java.io.IOException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.*
import org.junit.Test

class BluetoothChannelTest {
    private class Socket : Closeable {
        var closed = false
        override fun close() { closed = true }
    }

    private class Attempt {
        var current = true
        var now = 0L
        var sessions = 0
        val sockets = mutableListOf<Socket>()
        val budgets = mutableListOf<Long>()
        val reports = mutableListOf<Pair<String, Boolean>>()
        var onPause: suspend () -> Unit = {}
        var onSession: () -> Unit = {}
        var bonded = true
        var platformCode: Int? = null

        suspend fun run(dial: (Int) -> Unit) = withBluetoothChannel(
            isCurrent = { current },
            create = { Socket().also(sockets::add) },
            connect = { socket, budget ->
                assertFalse(socket.closed)
                budgets.add(budget)
                dial(budgets.size)
            },
            classify = { error ->
                platformCode?.let(BluetoothChannelFailure::platform) ?: BluetoothChannelFailure.io(error, bonded)
            },
            report = { reason, retry -> reports.add(reason to retry) },
            now = { now },
            pause = { delay ->
                assertTrue(sockets.all { it.closed })
                assertEquals(1_500L, delay)
                now += delay
                onPause()
            },
        ) { socket ->
            assertFalse(socket.closed)
            sessions++
            onSession()
        }
    }

    @Test fun failedFirstChannelUsesFreshSocketAndSharesOriginalDeadline() = runBlocking {
        val attempt = Attempt()
        attempt.run { index ->
            if (index == 1) {
                attempt.now += 800
                throw IOException("private peer details")
            }
        }
        assertEquals(listOf(30_000L, 27_700L), attempt.budgets)
        assertEquals(listOf("io" to true), attempt.reports)
        assertNotSame(attempt.sockets.first(), attempt.sockets.last())
        assertTrue(attempt.sockets.all { it.closed })
        assertEquals(1, attempt.sessions)
    }

    @Test fun secondFailureIsFinal() {
        val attempt = Attempt()
        assertThrows(IOException::class.java) {
            runBlocking { attempt.run { throw IOException() } }
        }
        assertEquals(listOf("io" to true, "io" to false), attempt.reports)
        assertEquals(2, attempt.sockets.size)
        assertTrue(attempt.sockets.all { it.closed })
        assertEquals(0, attempt.sessions)
    }

    @Test fun cancellationDuringBackoffStopsTheRetry() = runBlocking {
        val attempt = Attempt()
        val waiting = CompletableDeferred<Unit>()
        attempt.onPause = { waiting.complete(Unit); awaitCancellation() }
        val job = launch { attempt.run { throw IOException() } }
        withTimeout(3_000) { waiting.await() }
        job.cancelAndJoin()
        assertTrue(attempt.sockets.single().closed)
        assertEquals(0, attempt.sessions)
    }

    @Test fun staleAttemptCannotReplaceAnotherConnection() = runBlocking {
        val attempt = Attempt()
        attempt.onPause = { attempt.current = false }
        attempt.run { throw IOException() }
        assertTrue(attempt.sockets.single().closed)
        assertEquals(0, attempt.sessions)
    }

    @Test fun noRetryAtDeadlineOrOnUnclassifiedFirstPairingError() {
        for (bonded in listOf(true, false)) {
            val attempt = Attempt()
            attempt.bonded = bonded
            assertThrows(IOException::class.java) {
                runBlocking {
                    attempt.run {
                        attempt.now += if (bonded) 30_000 else 100
                        throw IOException()
                    }
                }
            }
            assertEquals(listOf("io" to false), attempt.reports)
            assertTrue(attempt.sockets.single().closed)
        }
    }

    @Test fun permissionFailureNeverRetries() {
        val attempt = Attempt()
        assertThrows(SecurityException::class.java) {
            runBlocking { attempt.run { throw SecurityException() } }
        }
        assertTrue(attempt.reports.isEmpty())
        assertTrue(attempt.sockets.single().closed)
    }

    @Test fun denialFromAndroidIsReportedAndNeverRetriedEvenWhenBonded() {
        val attempt = Attempt()
        attempt.platformCode = BluetoothSocketException.L2CAP_INSUFFICIENT_AUTHORIZATION
        assertThrows(IOException::class.java) {
            runBlocking { attempt.run { throw IOException("private peer details") } }
        }
        assertEquals(listOf("android_5" to false), attempt.reports)
        assertTrue(attempt.sockets.single().closed)
    }

    @Test fun fallbackStatusNeverIncludesDeviceDetails() {
        fun reason(message: String) = BluetoothChannelFailure.io(IOException(message), bonded = false).reason
        assertEquals("status_133", reason("Connection failure, status: 133"))
        assertEquals("io", reason("Connection failure, status: 133 peer details"))
        assertEquals("io", reason("Connection failure, status: 123456"))
    }

    @Test fun deadlineDuringBackoffDoesNotCreateAnotherSocket() {
        val attempt = Attempt()
        attempt.onPause = { attempt.now += 30_000 }
        assertThrows(java.net.SocketTimeoutException::class.java) {
            runBlocking { attempt.run { throw IOException() } }
        }
        assertTrue(attempt.sockets.single().closed)
        assertEquals(0, attempt.sessions)
    }

    @Test fun failureAfterOpenCannotRestartTheSession() {
        val attempt = Attempt()
        attempt.onSession = { throw IOException() }
        assertThrows(IOException::class.java) { runBlocking { attempt.run {} } }
        assertEquals(1, attempt.sessions)
        assertTrue(attempt.reports.isEmpty())
        assertTrue(attempt.sockets.single().closed)
    }

    @Test fun onlyKnownTemporaryPlatformCodesCanRetry() {
        val transient = setOf(
            BluetoothSocketException.L2CAP_ACL_FAILURE,
            BluetoothSocketException.L2CAP_NO_RESOURCES,
            BluetoothSocketException.L2CAP_TIMEOUT,
            BluetoothSocketException.SOCKET_CONNECTION_FAILURE,
        )
        for (code in -1..22) {
            val error = BluetoothChannelFailure.platform(code)
            assertEquals("android_$code", error.reason)
            assertEquals(code in transient, error.retryable)
        }
    }
}
