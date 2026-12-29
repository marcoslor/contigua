package app.contigua.web

import app.contigua.e2ee.KeyPin
import app.contigua.proto.Crypto
import app.contigua.proto.Json
import java.io.ByteArrayInputStream
import java.math.BigInteger
import java.security.KeyFactory
import java.security.PrivateKey
import java.security.Signature
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate
import java.security.interfaces.ECPublicKey
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.security.spec.PKCS8EncodedKeySpec
import java.util.Base64

/** The two DTLS certificates of one connection, taken from the connection, never from a message. */
class WebEnds(val browser: ByteArray, val phone: ByteArray) {
    /** What takes the TLS exporter's place in the six digits (WEB-8). */
    fun binding(): ByteArray = KeyPin.digest("contigua-web-bind-v1".toByteArray() + browser + phone)
}

/** The phone's identity, the one its TLS certificate carries, to sign with. */
class WebIdentity(private val key: PrivateKey, private val public: ECPublicKey) {
    val point: ByteArray = KeyPin.encodePoint(public.w)
    val fingerprint: ByteArray = KeyPin.digest(point)

    fun sign(bytes: ByteArray): ByteArray =
        WebProof.raw(Signature.getInstance("SHA256withECDSA").run { initSign(key); update(bytes); sign() })

    companion object {
        fun of(certPem: String, keyPem: String): WebIdentity {
            val cert = CertificateFactory.getInstance("X.509")
                .generateCertificate(ByteArrayInputStream(certPem.toByteArray())) as X509Certificate
            val der = Base64.getMimeDecoder().decode(keyPem.lines().filterNot { it.startsWith("-----") }.joinToString(""))
            return WebIdentity(KeyFactory.getInstance("EC").generatePrivate(PKCS8EncodedKeySpec(der)), cert.publicKey as ECPublicKey)
        }
    }
}

/** Who is at the other end: `web.auth` (docs/PROTOCOL.md "Browsers", WEB-6). */
object WebProof {
    const val BROWSER = "browser"
    const val PHONE = "phone"
    private val HEX130 = Regex("04[0-9a-f]{128}")
    private val HEX128 = Regex("[0-9a-f]{128}")

    fun signed(role: String, ends: WebEnds, receiver: ByteArray?): ByteArray =
        "contigua-web-auth-v1$role".toByteArray() + ends.browser + ends.phone + (receiver ?: ByteArray(32))

    /** [receiver] is the pinned browser, or null while it is not known. [more] is the note key and the id an invited one gets. */
    fun prove(me: WebIdentity, ends: WebEnds, receiver: ByteArray?, more: Map<String, Any?> = emptyMap()): Map<String, Any?> =
        linkedMapOf<String, Any?>(
            "t" to "web.auth", "point" to Crypto.toHex(me.point), "sig" to Crypto.toHex(me.sign(signed(PHONE, ends, receiver))),
        ) + more

    /**
     * The fingerprint of the browser that signed, or null. With [pin] only that key will do, and it has to know [me];
     * without one it may not know me yet.
     */
    fun check(message: Map<String, Any?>, ends: WebEnds, me: ByteArray, pin: ByteArray?): ByteArray? {
        if (message["t"] != "web.auth" || message.keys != setOf("t", "point", "sig")) return null
        val point = Json.str(message["point"])?.takeIf(HEX130::matches)?.let(::unhex) ?: return null
        val sig = Json.str(message["sig"])?.takeIf(HEX128::matches)?.let(::unhex) ?: return null
        val fingerprint = KeyPin.digest(point)
        if (pin != null && !pin.contentEquals(fingerprint)) return null
        val key = publicKey(point) ?: return null
        fun says(receiver: ByteArray?): Boolean = runCatching {
            Signature.getInstance("SHA256withECDSA").run { initVerify(key); update(signed(BROWSER, ends, receiver)); verify(der(sig)) }
        }.getOrDefault(false)
        return fingerprint.takeIf { says(me) || (pin == null && says(null)) }
    }

    /** Null for a point that is not on P-256: the platform's own check is not one to lean on. */
    private fun publicKey(point: ByteArray): ECPublicKey? = runCatching {
        val x = BigInteger(1, point.copyOfRange(1, 33))
        val y = BigInteger(1, point.copyOfRange(33, 65))
        if (x >= P || y >= P || (y * y).mod(P) != (x * x * x - THREE * x + B).mod(P)) return null
        val params = java.security.AlgorithmParameters.getInstance("EC")
            .apply { init(java.security.spec.ECGenParameterSpec("secp256r1")) }
            .getParameterSpec(java.security.spec.ECParameterSpec::class.java)
        KeyFactory.getInstance("EC").generatePublic(ECPublicKeySpec(ECPoint(x, y), params)) as ECPublicKey
    }.getOrNull()

    /** The platform's DER `SEQUENCE { r, s }` as `r ‖ s`, 64 bytes. */
    internal fun raw(der: ByteArray): ByteArray {
        val rLength = der[3].toInt()
        fun part(at: Int, length: Int): ByteArray {
            val n = BigInteger(1, der.copyOfRange(at, at + length)).toByteArray()
            val bare = if (n.size > 32) n.copyOfRange(n.size - 32, n.size) else n
            return ByteArray(32 - bare.size) + bare
        }
        return part(4, rLength) + part(6 + rLength, der[5 + rLength].toInt())
    }

    private fun der(raw: ByteArray): ByteArray {
        fun part(from: Int): ByteArray = BigInteger(1, raw.copyOfRange(from, from + 32)).toByteArray().let { byteArrayOf(2, it.size.toByte()) + it }
        val body = part(0) + part(32)
        return byteArrayOf(0x30, body.size.toByte()) + body
    }

    private val P = BigInteger("ffffffff00000001000000000000000000000000ffffffffffffffffffffffff", 16)
    private val B = BigInteger("5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b", 16)
    private val THREE = BigInteger.valueOf(3)
}
