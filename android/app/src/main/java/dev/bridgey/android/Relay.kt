package dev.bridgey.android

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import androidx.core.content.edit
import java.net.InetSocketAddress
import java.net.Socket
import java.security.KeyStore
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import javax.net.ssl.SSLSocket
import javax.net.ssl.SSLSocketFactory

internal enum class RelaySetupResult(private val value: String) {
    ACCEPTED("yes"), DECLINED("no"), ALREADY_CONFIGURED("configured");

    fun payload(request: String) = "relay1:$request:$value".toByteArray()
}

internal class RelayProfile private constructor(
    val peer: String,
    val host: String,
    private val access: String,
    private val key: ByteArray,
    val extended: Boolean = false,
) {
    companion object {
        const val WIRE_LIMIT = 96 * 1024
        const val EXTENDED = "relay_extended"
        private const val LOCAL_GRANT = "\nextended-v1"
        val features = setOf(BridgeyFeature.BATTERY, BridgeyFeature.CLIPBOARD, BridgeyFeature.PING)
        val kinds = setOf(
            "pairing.offer", "pairing.answer", "pairing.intro", "pairing.confirm", "pairing.cancel",
            "heartbeat.ping", "heartbeat.pong", "features.update", "battery.update",
            "clipboard.rich", "clipboard.update", "clipboard.ack", "clipboard.rejected",
            "ping.request", "ping.ack",
        )
        private val domain = Regex("""([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}""")

        // Only encrypted local storage can restore the grant. An invitation can never supply it.
        fun restore(value: String): RelayProfile? {
            val peer = value.substringBefore('\n')
            val invitation = value.substringAfter('\n', "")
            return parse(peer, invitation.removeSuffix(LOCAL_GRANT))
                ?.withExtendedAccess(invitation.endsWith(LOCAL_GRANT))
        }

        fun parse(peer: String, data: String): RelayProfile? {
            if (data.length > 400 || peer.isEmpty() || '\n' in peer || '\n' in data) return null
            val parts = data.split(':')
            if (parts.size != 4 || parts[0] != "bridgey1") return null
            val host = parts[1]
            if (host.length > 253 || !domain.matches(host) || host.endsWith(".local") || host.endsWith(".localhost")) return null
            if (!parts[2].matches(Regex("[a-f0-9]{64}"))) return null
            val key = runCatching { Base64.getDecoder().decode(parts[3]) }.getOrNull() ?: return null
            if (key.size != 32 || Base64.getEncoder().encodeToString(key) != parts[3]) return null
            return RelayProfile(peer, host, parts[2], key)
        }
    }

    fun withExtendedAccess(allowed: Boolean) = RelayProfile(peer, host, access, key, allowed)

    fun storedValue() = "$peer\nbridgey1:$host:$access:" + Base64.getEncoder().encodeToString(key) +
        if (extended) LOCAL_GRANT else ""

    fun connect(raw: Socket): SSLSocket {
        raw.connect(InetSocketAddress(host, 443), 8_000)
        val socket = (SSLSocketFactory.getDefault() as SSLSocketFactory).createSocket(raw, host, 443, true) as SSLSocket
        socket.sslParameters = socket.sslParameters.apply { endpointIdentificationAlgorithm = "HTTPS" }
        socket.soTimeout = 35_000
        socket.startHandshake()
        socket.outputStream.apply {
            write("BRIDGEY1 A $access\n".toByteArray())
            flush()
        }
        // The Mac may have already sent its first frame. Do not buffer past OK.
        val input = socket.inputStream
        require(input.read() == 79 && input.read() == 75 && input.read() == 10)
        return socket
    }

    fun seal(frame: String): String {
        val bytes = frame.toByteArray()
        require(bytes.size <= MAX_PROTOCOL_FRAME_BYTES)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"))
        require(cipher.iv.size == 12)
        return Base64.getEncoder().encodeToString(cipher.iv + cipher.doFinal(bytes))
    }

    fun open(line: String): String {
        require(line.length <= WIRE_LIMIT)
        val raw = Base64.getDecoder().decode(line)
        require(raw.size in 29..(MAX_PROTOCOL_FRAME_BYTES + 28))
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, raw, 0, 12))
        return cipher.doFinal(raw, 12, raw.size - 12).decodeToString(throwOnInvalidSequence = true)
    }
}

internal class RelayStorage(context: Context) {
    private val prefs = context.getSharedPreferences("private_relay", Context.MODE_PRIVATE)
    private val alias = "dev.bridgey.private-relay-v1"

    private fun storageKey(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256).build())
        }.generateKey()
    }

    fun load(): RelayProfile? = runCatching {
        val raw = Base64.getDecoder().decode(prefs.getString("config", null) ?: return null)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, storageKey(), GCMParameterSpec(128, raw, 0, 12))
        val text = cipher.doFinal(raw, 12, raw.size - 12).decodeToString()
        val profile = RelayProfile.restore(text) ?: return null
        if (prefs.getBoolean("force_basic", false)) profile.withExtendedAccess(false) else profile
    }.getOrNull()

    fun save(profile: RelayProfile): Boolean = runCatching {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, storageKey())
        require(cipher.iv.size == 12)
        val bytes = cipher.iv + cipher.doFinal(profile.storedValue().toByteArray())
        prefs.edit().putString("config", Base64.getEncoder().encodeToString(bytes)).remove("force_basic").commit()
    }.getOrDefault(false)

    // This fallback can only restrict access. An approval always requires an encrypted profile.
    fun restrictToBasic() { prefs.edit { putBoolean("force_basic", true) } }

    fun clear() { prefs.edit().clear().apply() }
}
