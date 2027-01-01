package dev.bridgey.android

import android.content.SharedPreferences
import java.security.KeyPair
import java.security.MessageDigest
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

// Never add an entry after the first launch. A discovery hint is not authorization.
internal class Migration07(private val store: SharedPreferences, pins: Map<String, String>) {
    init {
        if (!store.contains("start")) {
            val edit = store.edit().putLong("start", System.currentTimeMillis())
            pins.forEach { (id, key) -> edit.putString(id, NearbySelection.fingerprintOf(key)) }
            edit.apply()
        }
    }

    fun permits(id: String, key: String?): Boolean = key != null &&
        withinWindow(store.getLong("start", 0), System.currentTimeMillis()) &&
        store.getString(id, null) == NearbySelection.fingerprintOf(key)

    fun retire(id: String) {
        if (store.contains(id)) store.edit().remove(id).apply()
    }

    companion object {
        fun withinWindow(start: Long, now: Long) = start > 0 && now - start in 0 until 30L * 86400000
    }
}

// Build 55 initiator only. No automatic retry from the hybrid handshake.
internal object Legacy07 {
    fun pairingMaterial(pair: KeyPair, remoteBase64: String, sessionId: String): Crypto.PairingMaterial {
        require(remoteBase64.length == 88)
        val agreement = KeyAgreement.getInstance("ECDH")
        agreement.init(pair.private)
        agreement.doPhase(Crypto.decodePublicKey(java.util.Base64.getDecoder().decode(remoteBase64)), true)
        val sharedSecret = agreement.generateSecret()
        val salt = MessageDigest.getInstance("SHA-256").digest(sessionId.toByteArray())
        val extract = Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(salt, "HmacSHA256")) }
        val prk = extract.doFinal(sharedSecret)
        val expand = Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(prk, "HmacSHA256")) }
        val output = expand.doFinal("bridgey-pairing-v1".toByteArray() + byteArrayOf(1))
        val number = ((output[0].toLong() and 0xff) shl 24) or
            ((output[1].toLong() and 0xff) shl 16) or
            ((output[2].toLong() and 0xff) shl 8) or (output[3].toLong() and 0xff)
        return Crypto.PairingMaterial((number % 1_000_000).toString().padStart(6, '0'), output)
    }

}
