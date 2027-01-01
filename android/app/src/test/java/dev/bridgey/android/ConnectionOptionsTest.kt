package dev.bridgey.android

import dev.bridgey.core.discovery.DiscoveryTxtRecord
import java.io.File
import java.util.Base64
import java.util.Properties
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class ConnectionOptionsTest {
    private val id = "550e8400-e29b-41d4-a716-446655440000"
    private val qr = "bridgey:pair:1:$id:"
    private val vector = Properties().apply {
        File(System.getProperty("bridgey.repoRoot"), "protocol/test-vectors/crypto-v1.properties")
            .reader(Charsets.UTF_8).use { load(it) }
    }
    private val token = "a".repeat(64)
    private val key = vector.getProperty("expectedKey")
    private fun invitation(host: String) = "bridgey1:$host:$token:$key"

    @Test fun nearbyTapOnlyMatchesSelectedNewMacAndItsVerifiedKey() {
        val old = "Lq4FEd9OWOxzjsH4ZhpGh2JpwLVTT7+ZOvDNwjtUlJw="
        assertEquals(old, NearbySelection.fingerprintOf("test-signing-key"))
        val alias = "9ac20760-4017-4e16-a953-11682437ed49"
        val fp = NearbySelection.hint(alias, id, "test-signing-key")
        assertNotEquals(old, fp)
        assertNotEquals(fp, NearbySelection.hint(id, id, "test-signing-key"))
        fun peer(platform: String, fingerprint: String?) = DiscoveryTxtRecord.parse("demo",
            buildMap {
                put("id", alias.toByteArray())
                put("platform", platform.toByteArray())
                fingerprint?.let { put("pairfp", it.toByteArray()) }
            },
        ).copy(port = 42458)
        val mac = peer("macos", fp)
        val selected = requireNotNull(NearbySelection.fromTap(mac, emptySet()))
        assertTrue(selected.matches(id, "test-signing-key"))
        assertFalse(selected.matches(id, "different-key"))
        assertFalse(selected.matches("550e8400-e29b-41d4-a716-446655440001", "test-signing-key"))
        assertNull(NearbySelection.fromTap(mac.copy(deviceIdHint = id), setOf(id)))
        assertNull(NearbySelection.fromTap(mac.copy(port = 80), emptySet()))
        assertNull(NearbySelection.fromTap(mac.copy(deviceIdHint = null), emptySet()))
        assertNull(NearbySelection.fromTap(peer("android", fp), emptySet()))
        for (invalid in listOf(null, "bogus", fp + "=", "!".repeat(44))) {
            assertNull(NearbySelection.fromTap(peer("macos", invalid), emptySet()))
        }
    }

    @Test fun bluetoothAcceptsOnlyBridgeyDynamicLePorts() {
        fun port(suffix: String) = BluetoothService.port(java.util.UUID.fromString("5a742910-3afe-4831-a8af-9a9dc401" + suffix))
        assertEquals(128, port("0080"))
        assertEquals(255, port("00ff"))
        assertNull(port("007f"))
        assertNull(port("0100"))
        assertNull(BluetoothService.port(java.util.UUID.fromString("5a742910-3afe-4831-a8af-9a9dc4020080")))
        assertTrue(BridgeyFeature.MEDIA in BluetoothService.features)
        assertTrue(BridgeyFeature.FILES in BluetoothService.features)
        assertFalse(BridgeyFeature.FILES in RelayProfile.features)
        val kinds = setOf(
            "files.offer", "files.accept", "files.rejected", "files.chunk", "files.chunk.ack",
            "files.complete", "files.complete.ack", "files.cancel", "files.cancel.ack",
        )
        assertEquals(kinds, BluetoothService.kinds.filter { it.startsWith("files.") }.toSet())
        assertTrue(kinds.intersect(RelayProfile.kinds).isEmpty())
    }

    @Test fun bluetoothRequiresAnExplicitGrantForEveryFeatureAndKeepsRelaySeparate() {
        assertEquals(BridgeyFeature.entries.toSet() - BridgeyFeature.REMOTE_INPUT, BluetoothService.features)
        assertTrue(defaultFeatureState(bluetooth = true).values.none { it })
        assertTrue(defaultFeatureState().getValue(BridgeyFeature.NOTIFICATIONS))
        val commands = setOf(
            "find.start", "find.stop", "find.started", "find.stopped",
            "notifications.post", "notifications.remove", "notifications.dismiss", "notifications.action",
            "calls.request", "calls.started", "calls.confirmation_required", "calls.rejected",
            "quick.request", "quick.result",
        )
        assertTrue(BluetoothService.kinds.containsAll(commands))
        assertTrue(commands.intersect(RelayProfile.kinds).isEmpty())
        assertFalse(BluetoothService.kinds.any { it.startsWith("relay.") })
    }

    @Test fun bluetooth51DisablesNewFeaturesAndPermissionChangesTakeEffect() {
        val old = setOf("battery", "clipboard", "ping", "media", "files")
        val values = org.json.JSONObject()
        BridgeyFeature.entries.forEach { values.put(it.key, it.key in old) }
        assertEquals(old, peerFeatures(values)!!.filterValues { it }.keys.map { it.key }.toSet())
        for (feature in BridgeyFeature.entries.filterNot { it.key in old }) {
            values.put(feature.key, true)
            val granted = peerFeatures(values)!!.getValue(feature)
            assertTrue(effectiveFeatureAvailable(true, granted))
            assertFalse(effectiveFeatureAvailable(false, granted))
            values.put(feature.key, false)
            assertFalse(effectiveFeatureAvailable(true, peerFeatures(values)!!.getValue(feature)))
        }
        assertNull(peerFeatures(values.put("calls", "true")))
        values.remove("calls")
        assertFalse(peerFeatures(values)!!.getValue(BridgeyFeature.CALLS))
        values.remove("notifications")
        assertNull(peerFeatures(values))
    }

    @Test fun bluetoothRefreshesAndRetractsActiveCallsOncePerGrantChange() {
        val stream = byteArrayOf().inputStream()
        val session = PairingCoordinator.Session(stream, stream, java.io.ByteArrayOutputStream(), null, null, true) { 0L }
        assertFalse(session.callStatusChanged(false))
        assertTrue(session.callStatusChanged(true))
        assertFalse(session.callStatusChanged(true))
        assertTrue(session.callStatusChanged(false))
        assertFalse(session.callStatusChanged(false))
        assertTrue(session.callStatusChanged(true))
    }

    @Test fun bluetoothChunkOnlyAdvancesOnTheMatchingTransferAndSequence() = runBlocking {
        val acks = BluetoothFileAcks()
        val chunk = Message("files.chunk", "session", transferId = id, sequence = 2L)
        val first = async(start = CoroutineStart.UNDISPATCHED) { acks.sendChunk(chunk) { true } }
        acks.acknowledge("other", 2L)
        acks.acknowledge(id, 1L)
        acks.acknowledge(id, 3L)
        assertFalse(first.isCompleted)
        acks.acknowledge(id, 2L)
        assertTrue(first.await())
        assertTrue(acks.sendChunk(chunk.copy(sequence = 3L)) {
            acks.acknowledge(it.transferId, it.sequence)
            true
        })
    }

    @Test fun bluetoothChunkTimeoutFailureAndCancellationReleaseTheWaiter() = runBlocking {
        val acks = BluetoothFileAcks(timeoutMs = 100L)
        val chunk = Message("files.chunk", "session", transferId = id, sequence = 0L)
        assertFalse(acks.sendChunk(chunk) { false })
        assertFalse(acks.sendChunk(chunk) { true })
        val pending = async(start = CoroutineStart.UNDISPATCHED) { acks.sendChunk(chunk) { true } }
        pending.cancelAndJoin()
        assertTrue(acks.sendChunk(chunk) {
            acks.acknowledge(it.transferId, it.sequence)
            true
        })
    }

    @Test fun bluetoothDiscoveryRequiresAConnectableBridgeyService() {
        fun uuid(value: String) = java.util.UUID.fromString(value)
        val other = uuid("5a742910-3afe-4831-a8af-9a9dc4020080")
        val invalid = uuid("5a742910-3afe-4831-a8af-9a9dc4010100")
        val match = uuid("5a742910-3afe-4831-a8af-9a9dc40100a3")
        assertNull(BluetoothService.advertisedPort(true, emptySequence()))
        assertNull(BluetoothService.advertisedPort(false, sequenceOf(match)))
        assertNull(BluetoothService.advertisedPort(true, sequenceOf(other, invalid)))
        assertEquals(0xa3, BluetoothService.advertisedPort(true, sequenceOf(other, invalid, match)))
    }

    @Test fun scanUsesOnlyPrivateLiteralAddresses() {
        val invite = LocalInvitation.parse(qr + "192.168.10.1,172.31.0.2,10.0.1.1")!!
        assertEquals("qr:$id", invite.id)
        assertEquals(listOf("192.168.10.1", "172.31.0.2", "10.0.1.1"), invite.hosts.map { it.hostAddress })
        for (host in listOf("", "127.0.0.1", "0.0.0.0", "169.254.169.254", "172.32.0.1", "::1",
            "host.example", "10.0.0.1:80", "10.0.0.1,10.0.0.1", "10.0.0.256", "010.0.0.1",
            "10.0.0.1,10.0.0.2,10.0.0.3,10.0.0.4,10.0.0.5", "10.0.0.1,8.8.8.8"
        )) assertNull(host, LocalInvitation.parse(qr + host))
        assertNull(LocalInvitation.parse("https://example.org"))
        assertNull(LocalInvitation.parse("bridgey:pair:1:bad:10.1.2.3"))
    }

    @Test fun cameraLinksRequireExactHttpsOriginPathAndPrivatePayload() {
        val base = "https://bridgey.ai/pair/"
        val fragment = "#1:$id:192.168.10.1,172.31.0.2,10.0.1.1"
        val invite = LocalInvitation.fromCameraLink(base + fragment)!!
        assertEquals("qr:$id", invite.id)
        assertEquals(LocalInvitation.parse(qr + "192.168.10.1,172.31.0.2,10.0.1.1")!!.hosts, invite.hosts)
        assertEquals(invite.hosts, LocalInvitation.parse(base + fragment)!!.hosts)
        assertNull(LocalInvitation.fromCameraLink(null))
        assertNull(LocalInvitation.fromCameraLink(qr + "10.0.0.1"))
        for (prefix in listOf(
            "http://bridgey.ai/pair/", "https://bridgey.ai.evil.invalid/pair/",
            "https://bridgey.ai@host.invalid/pair/", "https://bridgey.ai:443/pair/",
            "https://bridgey.ai/pair", "https://bridgey.ai/pair/?x=1", "https://bridgey.ai/pair/%23",
        )) assertNull(prefix, LocalInvitation.fromCameraLink(prefix + fragment))
        for (value in listOf(
            "", fragment + ":80", fragment + "#other", fragment + ",1.1.1.1",
            "#1:$id:localhost", "#1:$id:10.0%2e0.1", "#2:$id:10.0.0.1", "#1:$id:10.0.0.1\n",
        )) assertNull(value, LocalInvitation.fromCameraLink(base + value))
    }

    @Test fun relayRequiresAnInvitationAndRestrictsActions() {
        for (host in listOf("x.local", "host.localhost", "localhost", "-bad.org", "https://relay.example.org",
            "127.0.0.1", "relay.example.org/path", "example.org:443", "bad..org", "relay.example.org\n"
        )) assertNull(host, RelayProfile.parse(id, invitation(host)))
        assertNull(RelayProfile.parse(id, "bridgey1:example.org:$token"))
        assertNull(RelayProfile.parse(id, "bridgey1:example.org:$token:AQID"))
        val config = RelayProfile.parse(id, invitation("relay.example.org"))!!
        assertEquals(id + "\n" + invitation("relay.example.org"), config.storedValue())
        assertEquals(setOf(BridgeyFeature.CLIPBOARD, BridgeyFeature.BATTERY, BridgeyFeature.PING), RelayProfile.features)
        assertFalse(RelayProfile.kinds.any { it.startsWith("files.") || it.startsWith("quick.") || it.startsWith("relay.") })
    }

    @Test fun relaySetupResultsBindTheRequestAndKeepExistingAnswersCompatible() {
        assertEquals("relay1:$id:yes", RelaySetupResult.ACCEPTED.payload(id).decodeToString())
        assertEquals("relay1:$id:no", RelaySetupResult.DECLINED.payload(id).decodeToString())
        assertEquals("relay1:$id:configured", RelaySetupResult.ALREADY_CONFIGURED.payload(id).decodeToString())
    }

    @Test fun relayGrantCanOnlyBeRestoredFromTheSameLocalProfile() {
        val code = invitation("relay.example.org")
        val profile = requireNotNull(RelayProfile.parse(id, code))
        assertFalse(profile.extended)
        assertFalse(requireNotNull(RelayProfile.restore(profile.storedValue())).extended)
        assertNull(RelayProfile.parse(id, code + "\nextended-v1"))
        assertNull(RelayProfile.restore(profile.storedValue() + "\nextended-v2"))
        val saved = profile.withExtendedAccess(true).storedValue()
        val restored = requireNotNull(RelayProfile.restore(saved))
        assertTrue(restored.extended)
        assertEquals(id, restored.peer)
        assertEquals(profile.host, restored.host)
        assertEquals(profile.storedValue(), restored.withExtendedAccess(false).storedValue())
        assertFalse(requireNotNull(RelayProfile.parse(id, code)).extended)
    }

    @Test fun relayNeedsLocalConsentAndMacAcknowledgementForEachSession() {
        fun session(granted: Boolean): PairingCoordinator.Session {
            val stream = byteArrayOf().inputStream()
            val profile = requireNotNull(RelayProfile.parse(id, invitation("relay.example.org")))
            return PairingCoordinator.Session(stream, stream, java.io.ByteArrayOutputStream(), null,
                profile.withExtendedAccess(granted)) { 0L }
        }
        val basic = session(false)
        assertFalse(basic.updateRelayAccess(true))
        val approved = session(true)
        assertFalse(approved.allowsRelayMessage("files.offer"))
        assertTrue(approved.updateRelayAccess(true))
        assertFalse(approved.updateRelayAccess(true))
        assertEquals(BridgeyFeature.entries.toSet() - BridgeyFeature.REMOTE_INPUT, BridgeyFeature.entries.filter(approved::allowsRelayFeature).toSet())
        for (kind in BluetoothService.kinds) {
            assertTrue(kind, approved.allowsRelayMessage(kind))
            assertEquals(kind, kind in RelayProfile.kinds, basic.allowsRelayMessage(kind))
        }
        assertFalse(approved.allowsRelayMessage("relay.offer"))
        assertFalse(approved.allowsRelayMessage("other"))
        assertFalse(session(true).allowsRelayMessage("files.chunk"))
        assertTrue(approved.updateRelayAccess(false))
        assertTrue(approved.allowsRelayMessage("ping.request"))
        assertFalse(approved.allowsRelayMessage("calls.request"))
        assertFalse(approved.allowsRelayMessage("files.chunk"))
    }

    @Test fun relayOpensSharedVectorAndRejectsDamage() {
        val profile = RelayProfile.parse(id, invitation("relay.example.org"))!!
        val line = vector.getProperty("aesNonce") + vector.getProperty("aesCiphertext")
        assertEquals(vector.getProperty("aesPlaintext"), profile.open(line))
        val bad = Base64.getDecoder().decode(line)
        bad[15] = (bad[15].toInt() xor 1).toByte()
        assertTrue(runCatching { profile.open(Base64.getEncoder().encodeToString(bad)) }.isFailure)
        val frame = "a".repeat(MAX_PROTOCOL_FRAME_BYTES)
        val sealed = profile.seal(frame)
        assertTrue(sealed.length < RelayProfile.WIRE_LIMIT)
        assertEquals(frame, profile.open(sealed))
        assertNotEquals(sealed, profile.seal(frame))
        assertTrue(runCatching { profile.seal(frame + "!") }.isFailure)
    }
}
