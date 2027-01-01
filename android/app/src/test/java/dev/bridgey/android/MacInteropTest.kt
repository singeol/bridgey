package dev.bridgey.android

import com.google.zxing.BinaryBitmap
import com.google.zxing.DecodeHintType
import com.google.zxing.PlanarYUVLuminanceSource
import com.google.zxing.common.HybridBinarizer
import com.google.zxing.qrcode.QRCodeReader
import dev.bridgey.core.discovery.DiscoveredPeer
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.Base64
import java.util.UUID
import java.util.concurrent.TimeUnit
import kotlin.math.sqrt
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.json.JSONObject
import org.junit.Assert.*
import org.junit.Test

// Run with ci/test-interop.sh. No Android runtime, personal identity, system
// clipboard, user files or trust store. Files use generated data in a temporary directory.
class MacInteropTest {
    private val loopback = InetAddress.getByName("127.0.0.1")
    private val mac = DiscoveredPeer("test", "mac", "Mac", "macos", 3, "mac.local.", 42458)
    private fun id() = UUID.randomUUID().toString()

    @Test fun macReconnectsAndExchangesDataAfterSocketLoss() = scenario("mac")
    @Test fun androidRecoversWhenOnlyThePhoneSeesTheMac() = scenario("reverse")
    @Test fun macQrPixelsProduceAnAcceptedExpiringInvitation() = scenario("qr")
    @Test fun sameQrWorksAfterAnUnrelatedLanReconnect() = scenario("qrRetry")
    @Test fun relayRequiresConsentExchangesFilesAndActionsThenRevokesAccess() = scenario("relayExtended")
    @Test fun relayProfileAndFramesWorkInBothDirections() = scenario("relay")
    @Test fun bluetoothFileRoundTripUsesAcknowledgedChunks() = scenario("bluetoothFiles")
    @Test fun bluetoothExchangesGrantsFindLinksNotificationsAndCallConfirmation() = scenario("bluetoothActions")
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
                            dial(port).use { exchange(it, ::line, outgoing = true, backgroundRetry = true) }
                        }
                        dial(port).use { exchange(it, ::line, outgoing = true, invitation = invitation) }
                    }
                    "bluetoothFiles", "bluetoothActions" -> server.accept().use { exchange(it, ::line, bluetoothMode = mode) }
                    "relay", "relayExtended" -> {
                        val profile = requireNotNull(RelayProfile.parse("mac", line()))
                        server.accept().use { exchange(it, ::line, relay = profile.withExtendedAccess(mode == "relayExtended")) }
                    }
                    else -> {
                        val first = server.accept().use { exchange(it, ::line) }
                        // Closing the live socket triggers Session.onFailure on the Mac.
                        val second = if (mode == "mac") {
                            assertNull(lanReconnectCandidate(listOf(mac), setOf("mac"), "phone", null))
                            server.accept().use { exchange(it, ::line) }
                        } else {
                            val route = lanReconnectCandidate(listOf(mac), setOf("mac"), "phone", "mac")
                            assertTrue(requireNotNull(route).reverse)
                            runBlocking {
                                withTimeout(8_000) {
                                    val restored = CompletableDeferred<String>()
                                    val watcher = launch {
                                        flowOf(route).watchIdleLan(cooldown = { 0L }) {
                                            assertEquals(mac, it.peer)
                                            restored.complete(dial().use { socket -> exchange(socket, ::line, outgoing = true) })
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
        socket: Socket, peerLine: () -> String, outgoing: Boolean = false, invitation: LocalInvitation? = null, relay: RelayProfile? = null,
        backgroundRetry: Boolean = false, bluetoothMode: String? = null,
    ): String {
        socket.soTimeout = 5_000
        val session = PairingCoordinator.Session(socket, socket.getInputStream(), socket.getOutputStream(),
            invitation?.id, relay, bluetooth = bluetoothMode != null) { System.nanoTime() / 1_000_000 }
        fun read(kind: String): Message {
            val message = checkNotNull(session.readMessage()) { "EOF while waiting for $kind" }
            assertEquals(kind, message.kind)
            if (session.id.isNotEmpty()) assertEquals(session.id, message.sessionId)
            return message
        }
        session.initiatedLocally = outgoing
        val remote = if (outgoing) {
            session.id = id()
            session.sendOffer()
            read("pairing.answer")
        } else {
            read("pairing.offer").also { session.id = UUID.fromString(it.sessionId).toString() }
        }
        assertNull(remote.deviceId)
        assertNull(remote.deviceName)
        session.acceptShare(requireNotNull(remote.publicKey))
        session.localTag = "phone"
        session.remoteTag = "mac"
        val hash = java.security.MessageDigest.getInstance("SHA-256").digest(session.transcript())
        assertEquals(Base64.getEncoder().encodeToString(hash), peerLine())
        assertEquals(session.code, peerLine())
        val key = requireNotNull(session.pairingKey)
        val channel = requireNotNull(session.channel)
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

        if (relay != null) {
            assertFalse(session.send(Message("files.offer", session.id)))
            assertFalse(session.send(Message("calls.request", session.id)))
        }
        if (bluetoothMode == "bluetoothActions" || relay?.extended == true) {
            actionRoundTrip(session, key, ::read) { kind, payload -> send(kind, payload.toString().toByteArray()) }
        } else if (bluetoothMode == "bluetoothFiles") {
            fileRoundTrip(session, key, ::read)
        } else if (relay == null) {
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

    private fun actionRoundTrip(
        session: PairingCoordinator.Session, key: ByteArray, read: (String) -> Message, send: (String, JSONObject) -> Unit,
    ) {
        fun receive(kind: String): Pair<String, JSONObject> {
            val message = read(kind)
            val request = requireNotNull(message.messageId)
            assertTrue(session.acceptMessageId(request))
            val data = checkNotNull(Crypto.decrypt(key, message.nonce!!, message.ciphertext!!))
            return request to JSONObject(data.decodeToString())
        }
        fun grants(features: Set<BridgeyFeature>, callStatus: Boolean? = null, grant: Boolean = true) {
            val values = JSONObject()
            BridgeyFeature.entries.forEach { values.put(it.key, it in features) }
            if (callStatus != null) values.put("call_status", callStatus)
            if (session.relay != null) values.put(RelayProfile.EXTENDED, grant)
            send("features.update", JSONObject().put("version", 1).put("name", "Phone").put("features", values))
            val response = receive("features.update").second
            assertEquals(1, response.getInt("version"))
            val received = response.getJSONObject("features")
            assertEquals(features, peerFeatures(received)!!.filterValues { it }.keys)
            assertEquals(callStatus == true, received.getBoolean("call_status"))
            if (session.relay != null) {
                session.updateRelayAccess(received.opt(RelayProfile.EXTENDED) == true)
                assertEquals(grant, session.extendedRelay)
            }
        }
        val previous = if (session.relay != null) RelayProfile.features else setOf(BridgeyFeature.BATTERY, BridgeyFeature.CLIPBOARD, BridgeyFeature.PING,
            BridgeyFeature.FILES, BridgeyFeature.MEDIA)
        grants(previous)
        grants(BluetoothService.features)
        grants(BluetoothService.features, callStatus = true)
        grants(BluetoothService.features, callStatus = false)
        if (session.relay != null) fileRoundTrip(session, key, read)
        send("battery.update", JSONObject().put("level", 67).put("isCharging", false))
        val battery = receive("battery.update").second
        assertEquals(81, battery.getInt("level"))
        assertTrue(battery.getBoolean("isCharging"))
        val mediaRequest = id()
        send("quick.request", JSONObject().put("version", 1).put("feature", "media").put("requestId", mediaRequest)
            .put("sequence", 1).put("action", "pause").put("value", "").put("expectedPlayer", "Music"))
        val mediaResult = receive("quick.result").second
        assertEquals(mediaRequest, mediaResult.getString("requestId"))
        assertTrue(mediaResult.getBoolean("accepted"))
        val snapshot = receive("media.state").second
        assertEquals("Music", snapshot.getString("player"))
        assertFalse(snapshot.getBoolean("playing"))
        val alert = JSONObject().put("alertId", "active")
        send("find.start", alert)
        assertEquals("active", receive("find.started").second.getString("alertId"))
        assertEquals("active", receive("find.stop").second.getString("alertId"))
        send("find.stopped", alert)

        val request = id()
        val url = "https://example.org/bridgey"
        send("quick.request", JSONObject().put("version", 1).put("feature", "links").put("requestId", request)
            .put("sequence", 1).put("action", "offer").put("value", url))
        val result = receive("quick.result").second
        assertEquals(request, result.getString("requestId"))
        assertTrue(result.getBoolean("accepted"))
        val offer = receive("quick.request").second
        assertTrue(session.quickSequence.accept(offer.getString("feature"), offer.getLong("sequence")))
        assertEquals(url, validatedWebLink(offer.getString("value")))
        send("quick.result", JSONObject().put("version", 1).put("feature", "links")
            .put("requestId", offer.getString("requestId")).put("accepted", true))

        val token = "b".repeat(64)
        val note = id()
        val action = JSONObject().put("actionToken", token).put("title", "Reply").put("allowsReply", true)
        send("notifications.post", JSONObject().put("packageName", "org.example.test").put("applicationName", "Test")
            .put("notificationId", note).put("title", "Test").put("text", "🌉".repeat(512)).put("timestamp", 123L)
            .put("actions", org.json.JSONArray().put(action)))
        val reply = receive("notifications.action").second
        assertEquals(note, reply.getString("notificationId"))
        assertEquals(token, reply.getString("actionToken"))
        assertEquals("Принято", reply.getString("replyText"))
        assertEquals(note, receive("notifications.dismiss").second.getString("notificationId"))
        send("notifications.remove", JSONObject().put("notificationId", note))
        val (callID, call) = receive("calls.request")
        assertEquals("+12025550142", normalizedPhoneNumber(call.getString("number")))
        assertTrue(session.send(Message(RemoteCallResult.CONFIRMATION_REQUIRED.wireKind, session.id, messageId = callID)))
        grants(previous, grant = false)
        if (session.relay != null) {
            assertFalse(session.send(Message("notifications.post", session.id)))
            assertFalse(session.send(Message("files.chunk", session.id)))
        }
    }

    private fun fileRoundTrip(session: PairingCoordinator.Session, key: ByteArray, read: (String) -> Message) {
        val id = id()
        val block = if (session.relay == null) BluetoothService.FILE_CHUNK_SIZE else 24 * 1024
        val data = ByteArray(9 * block + 157) { (it * 31 + it / block).toByte() }
        val hash = Base64.getEncoder().encodeToString(MessageDigest.getInstance("SHA-256").digest(data))
        fun encrypted(kind: String, payload: ByteArray, sequence: Long? = null): Message {
            val box = Crypto.encrypt(key, payload)
            return Message(kind, session.id, messageId = this.id(), nonce = box.nonce, ciphertext = box.ciphertext,
                transferId = if (kind == "files.complete") null else id, sequence = sequence)
        }
        fun decrypt(message: Message) = checkNotNull(Crypto.decrypt(key, message.nonce!!, message.ciphertext!!))
        val meta = JSONObject().put("transferId", id).put("sha256", hash)
        val completion = encrypted("files.complete", meta.toString().toByteArray())
        meta.put("name", "Тест.bin").put("mimeType", "application/octet-stream").put("size", data.size)
        assertTrue(session.send(encrypted("files.offer", meta.toString().toByteArray())))
        assertEquals(id, read("files.accept").transferId)
        runBlocking {
            for (offset in data.indices step block) {
                val chunk = data.copyOfRange(offset, minOf(offset + block, data.size))
                val message = encrypted("files.chunk", chunk, (offset / block).toLong())
                if (session.relay != null) {
                    assertTrue(session.sendFileChunk(message))
                    continue
                }
                val sender = async(start = CoroutineStart.UNDISPATCHED) { session.sendFileChunk(message) }
                assertFalse(sender.isCompleted)
                val ack = read("files.chunk.ack")
                assertEquals(id, ack.transferId)
                assertEquals(message.sequence, ack.sequence)
                checkNotNull(session.fileAcks).acknowledge(ack.transferId, ack.sequence)
                assertTrue(sender.await())
            }
        }
        assertTrue(session.send(completion))
        assertEquals(id, read("files.complete.ack").transferId)
        val offer = read("files.offer")
        val returned = JSONObject(decrypt(offer).decodeToString())
        val replyId = returned.getString("transferId")
        assertNotEquals(id, replyId)
        assertEquals(offer.transferId, replyId)
        assertEquals("Тест.bin", returned.getString("name"))
        assertEquals(hash, returned.getString("sha256"))
        assertEquals(data.size, returned.getInt("size"))
        fun reply(kind: String, sequence: Long? = null) =
            assertTrue(session.send(Message(kind, session.id, transferId = replyId, sequence = sequence)))
        reply("files.accept")
        val received = ByteArrayOutputStream()
        var sequence = 0L
        while (received.size() < data.size) {
            val chunk = read("files.chunk")
            assertEquals(replyId, chunk.transferId)
            assertEquals(sequence, chunk.sequence)
            val bytes = decrypt(chunk)
            assertTrue(bytes.size in 1..block)
            received.write(bytes)
            reply("files.chunk.ack", sequence++)
        }
        val done = JSONObject(decrypt(read("files.complete")).decodeToString())
        assertEquals(replyId, done.getString("transferId"))
        assertEquals(hash, done.getString("sha256"))
        assertArrayEquals(data, received.toByteArray())
        reply("files.complete.ack")
    }
}
