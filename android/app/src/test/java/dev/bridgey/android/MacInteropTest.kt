package dev.bridgey.android

import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import dev.bridgey.core.discovery.DiscoveredPeer
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.Base64
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlin.math.sqrt
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

// Run with ci/test-interop.sh. No Android runtime, personal identity, system
// clipboard, real file or trust store. Only the transport and codecs run here.
class MacInteropTest {
    private val loopback = InetAddress.getByName("127.0.0.1")
    private val mac = DiscoveredPeer("test", "mac", "Mac", "macos", 2, "mac.local.", 42458)
    private fun id() = UUID.randomUUID().toString()

    @Test fun macReconnectsAndExchangesDataAfterSocketLoss() = scenario("mac")
    @Test fun androidRecoversWhenOnlyThePhoneSeesTheMac() = scenario("reverse")
    @Test fun macQrPixelsProduceAnAcceptedExpiringInvitation() = scenario("qr")
    @Test fun sameQrWorksAfterAnUnrelatedLanReconnect() = scenario("qrRetry")
    @Test fun relayProfileAndFramesWorkInBothDirections() = scenario("relay")
    @Test fun bluetoothAdvertisementAndRouteCapabilitiesAgree() = scenario("capabilities")

    private fun scenario(mode: String) {
        ServerSocket(0, 1, loopback).use { server ->
            server.soTimeout = 10_000
            val process = ProcessBuilder(
                checkNotNull(System.getProperty("bridgey.macTestPeer")), mode, server.localPort.toString(),
            ).redirectError(ProcessBuilder.Redirect.INHERIT).start()
            try {
                val pipe = process.inputStream.bufferedReader()
                fun line() = checkNotNull(pipe.readLine()) { "Swift peer stopped during $mode" }
                fun dial(port: Int = line().toInt()) = Socket().apply { connect(InetSocketAddress(loopback, port), 5_000) }
                when (mode) {
                    "capabilities" -> {
                        assertEquals(0xa3, BluetoothService.advertisedPort(true, sequenceOf(UUID.fromString(line()))))
                        assertEquals(BluetoothService.features.map { it.key }.sorted(), line().split(','))
                        assertEquals(BluetoothService.kinds.sorted(), line().split(','))
                        assertEquals(RelayProfile.features.map { it.key }.sorted(), line().split(','))
                        assertEquals(RelayProfile.kinds.sorted(), line().split(','))
                    }
                    "qr", "qrRetry" -> {
                        val invitation = decodeQR(line())
                        val port = line().toInt()
                        if (mode == "qrRetry") {
                            // An automatic reconnection reaches the listener before the user scans.
                            dial(port).use { exchange(it, outgoing = true, backgroundRetry = true) }
                        }
                        dial(port).use { exchange(it, outgoing = true, invitation = invitation) }
                    }
                    "relay" -> {
                        val profile = requireNotNull(RelayProfile.parse("mac", line()))
                        server.accept().use { exchange(it, relay = profile) }
                    }
                    else -> {
                        val first = server.accept().use { exchange(it) }
                        // Closing the live socket triggers Session.onFailure on the Mac.
                        val second = if (mode == "mac") {
                            assertNull(lanReconnectCandidate(listOf(mac), setOf("mac"), "phone", null))
                            server.accept().use { exchange(it) }
                        } else {
                            val route = lanReconnectCandidate(listOf(mac), setOf("mac"), "phone", "mac")
                            assertTrue(requireNotNull(route).reverse)
                            runBlocking {
                                withTimeout(8_000) {
                                    val restored = CompletableDeferred<String>()
                                    val watcher = launch {
                                        flowOf(route).watchIdleLan(cooldown = { 0L }) {
                                            assertEquals(mac, it.peer)
                                            restored.complete(dial().use { socket -> exchange(socket, outgoing = true) })
                                        }
                                    }
                                    try { restored.await() } finally { watcher.cancelAndJoin() }
                                }
                            }
                        }
                        assertNotEquals(first, second)
                    }
                }
                assertTrue("Swift peer did not exit", process.waitFor(5, TimeUnit.SECONDS))
                assertEquals("Swift peer failed during $mode", 0, process.exitValue())
            } finally {
                process.destroyForcibly()
                process.waitFor(5, TimeUnit.SECONDS)
            }
        }
    }

    private fun decodeQR(raw: String): LocalInvitation {
        val pixels = Base64.getDecoder().decode(raw)
        val width = sqrt(pixels.size.toDouble()).toInt()
        assertEquals(width * width, pixels.size)
        val source = PlanarYUVLuminanceSource(pixels, width, width, 0, 0, width, width, false)
        val result = QRCodeReader().decode(BinaryBitmap(HybridBinarizer(source)), mapOf(DecodeHintType.PURE_BARCODE to true))
        val scanned = requireNotNull(LocalInvitation.parse(result.text))
        assertEquals(scanned.id, requireNotNull(LocalInvitation.fromCameraLink(result.text)).id)
        assertEquals(listOf("192.168.10.2", "10.0.0.3"), scanned.hosts.map { it.hostAddress })
        return scanned
    }

    private fun exchange(
        socket: Socket, outgoing: Boolean = false, invitation: LocalInvitation? = null, relay: RelayProfile? = null,
        backgroundRetry: Boolean = false,
    ): String {
        socket.soTimeout = 5_000
        val session = PairingCoordinator.Session(socket, socket.getInputStream(), socket.getOutputStream(),
            invitation?.id, relay) { System.nanoTime() / 1_000_000 }
        fun read(kind: String): Message {
            val message = checkNotNull(session.readMessage()) { "EOF while waiting for $kind" }
            assertEquals(kind, message.kind)
            if (session.id.isNotEmpty()) assertEquals(session.id, message.sessionId)
            return message
        }
        val pair = Crypto.generateKeyPair()
        fun hello(kind: String) {
            assertTrue(session.send(Message(kind, session.id, publicKey = Crypto.encodePublicKey(pair))))
        }
        val remote = if (outgoing) {
            session.id = id()
            hello("pairing.offer")
            read("pairing.answer")
        } else {
            read("pairing.offer").also {
                session.id = UUID.fromString(it.sessionId).toString()
                hello("pairing.answer")
            }
        }
        assertNull(remote.deviceId)
        assertNull(remote.deviceName)
        val key = Crypto.pairingMaterial(pair, requireNotNull(remote.publicKey), session.id).key
        val channel = PrivateChannel(key, initiator = outgoing)
        session.channel = channel
        if (invitation != null || backgroundRetry) {
            val tag = channel.tag("phone", "test-phone", local = true)
            assertTrue(session.send(Message("pairing.intro", session.id, deviceId = tag, messageId = invitation?.id)))
            if (backgroundRetry) {
                assertNull("An unrelated reconnect must be closed before confirmation", session.readMessage())
                return session.id
            }
            val intro = read("pairing.intro")
            assertEquals(requireNotNull(invitation).id, intro.messageId)
            assertEquals(channel.tag("mac", "test-mac", local = false), intro.deviceId)
        }

        fun send(kind: String, data: ByteArray, transfer: String? = null): String {
            val box = Crypto.encrypt(key, data)
            val request = id()
            assertTrue(session.send(Message(kind, session.id, messageId = request, nonce = box.nonce,
                ciphertext = box.ciphertext, transferId = transfer, sequence = transfer?.let { 0L })))
            return request
        }
        val ping = send("ping.request", JSONObject().put("version", 1).toString().toByteArray())
        assertEquals(ping, read("ping.ack").messageId)
        val rich = requireNotNull(RichClipboardContent.create("Привет 🌉\nBridgey", "<b>Привет 🌉</b><br>Bridgey"))
        val clipboard = send("clipboard.rich", rich.encode())
        assertEquals(clipboard, read("clipboard.ack").messageId)
        val response = read("clipboard.rich")
        assertNotEquals(clipboard, requireNotNull(response.messageId))
        val bytes = requireNotNull(Crypto.decrypt(key, response.nonce!!, response.ciphertext!!))
        assertEquals(rich, RichClipboardContent.decode(bytes))

        if (relay == null) {
            val transfer = id()
            send("files.chunk", ByteArray(24 * 1024) { it.toByte() }, transfer)
            val ack = read("files.chunk.ack")
            assertEquals(transfer, ack.transferId)
            assertEquals(0L, ack.sequence)
        }
        val heartbeat = id()
        assertTrue(session.send(Message("heartbeat.ping", session.id, messageId = heartbeat)))
        assertEquals(heartbeat, read("heartbeat.pong").messageId)
        return session.id
    }
}
