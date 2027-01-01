package dev.bridgey.android

import java.security.KeyPair
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.KeyAgreement
import org.bouncycastle.crypto.digests.SHA256Digest
import org.bouncycastle.crypto.generators.HKDFBytesGenerator
import org.bouncycastle.crypto.generators.MLKEMKeyPairGenerator
import org.bouncycastle.crypto.kems.MLKEMExtractor
import org.bouncycastle.crypto.kems.MLKEMGenerator
import org.bouncycastle.crypto.params.HKDFParameters
import org.bouncycastle.crypto.params.MLKEMKeyGenerationParameters
import org.bouncycastle.crypto.params.MLKEMParameters
import org.bouncycastle.crypto.params.MLKEMPrivateKeyParameters
import org.bouncycastle.crypto.params.MLKEMPublicKeyParameters

// Same fixed suite as HybridHandshake.swift. No JCA provider registration.
internal object HybridHandshake {
    private const val PREFIX = "v3-p256-mlkem768:"
    private const val POINT_BYTES = 65
    private const val PUBLIC_BYTES = 1184
    private const val CIPHERTEXT_BYTES = 1088
    private val parameters = MLKEMParameters.ml_kem_768
    private val random = SecureRandom()

    private fun share(ec: KeyPair, kem: ByteArray): String =
        PREFIX + Base64.getEncoder().encodeToString(Crypto.rawPublicKey(ec) + kem)

    private fun parse(wire: String, size: Int): Pair<ByteArray, ByteArray> {
        require(wire.length == PREFIX.length + 4 * ((POINT_BYTES + size + 2) / 3) && wire.startsWith(PREFIX))
        val encoded = wire.substring(PREFIX.length)
        val raw = Base64.getDecoder().decode(encoded)
        require(raw.size == POINT_BYTES + size && raw[0] == 4.toByte() &&
            Base64.getEncoder().encodeToString(raw) == encoded)
        return raw.copyOfRange(0, POINT_BYTES) to raw.copyOfRange(POINT_BYTES, raw.size)
    }

    class Offer : AutoCloseable {
        private var ec: KeyPair? = Crypto.generateKeyPair()
        private var sk: MLKEMPrivateKeyParameters?
        val wire: String

        init {
            val pair = MLKEMKeyPairGenerator().apply {
                init(MLKEMKeyGenerationParameters(random, parameters))
            }.generateKeyPair()
            sk = pair.private as MLKEMPrivateKeyParameters
            wire = share(checkNotNull(ec), (pair.public as MLKEMPublicKeyParameters).encoded)
        }

        @Synchronized fun finish(answer: String, sessionId: String): Crypto.PairingMaterial {
            try {
                val (point, ciphertext) = parse(answer, CIPHERTEXT_BYTES)
                val secret = MLKEMExtractor(checkNotNull(sk)).extractSecret(ciphertext)
                try {
                    return derive(checkNotNull(ec), point, secret, sessionId, wire, answer)
                } finally {
                    secret.fill(0)
                }
            } finally {
                close()
            }
        }

        @Synchronized override fun close() {
            ec = null
            sk?.destroy()
            sk = null
        }
    }

    class Response(val wire: String, val material: Crypto.PairingMaterial)

    fun respond(offer: String, sessionId: String): Response {
        val (point, pk) = parse(offer, PUBLIC_BYTES)
        val ec = Crypto.generateKeyPair()
        val encapsulation = MLKEMGenerator(random).generateEncapsulated(MLKEMPublicKeyParameters(parameters, pk))
        try {
            val answer = share(ec, encapsulation.encapsulation)
            val secret = encapsulation.secret
            try {
                return Response(answer, derive(ec, point, secret, sessionId, offer, answer))
            } finally {
                secret.fill(0)
            }
        } finally {
            encapsulation.destroy()
        }
    }

    internal fun derive(
        ec: KeyPair, point: ByteArray, kem: ByteArray, sessionId: String, offer: String, answer: String,
    ): Crypto.PairingMaterial {
        require(kem.size == 32)
        val agreement = KeyAgreement.getInstance("ECDH")
        agreement.init(ec.private)
        agreement.doPhase(Crypto.decodePublicKey(point), true)
        val input = ByteArray(64)
        val output = ByteArray(36)
        try {
            require(agreement.generateSecret(input, 0) == 32)
            kem.copyInto(input, 32)
            val context = listOf("bridgey-pairing-v3", sessionId, offer, answer).joinToString("\u0000")
            val salt = MessageDigest.getInstance("SHA-256").digest(context.toByteArray())
            HKDFBytesGenerator(SHA256Digest()).apply {
                init(HKDFParameters(input, salt, "bridgey-session-v3".toByteArray()))
                generateBytes(output, 0, output.size)
            }
            // Only the last four bytes are displayed. AES uses the first 32.
            var number = 0L
            for (i in 32..35) number = (number shl 8) or (output[i].toLong() and 0xff)
            return Crypto.PairingMaterial((number % 1_000_000).toString().padStart(6, '0'), output.copyOf(32))
        } finally {
            input.fill(0)
            output.fill(0)
        }
    }

    fun transcript(id: String, offererTag: String, answererTag: String, offer: String, answer: String): ByteArray =
        listOf("bridgey-auth-v3", id, offererTag, answererTag, offer, answer).joinToString("\u0000").toByteArray()
}
