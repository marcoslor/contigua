package app.contigua.web

import app.contigua.proto.Crypto
import app.contigua.proto.Json
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import java.security.GeneralSecurityException
import java.security.MessageDigest
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** A browser broke a rule of docs/PROTOCOL.md "Browsers". The message is a closed phrase, never what it sent. */
class WebException(message: String) : Exception(message)

/** Where the phone is and the certificate it will show (WEB-4). */
class WebCard(val address: String, val port: Int, val fingerprint: ByteArray) {
    /** Plain JSON, checked as the browser will check it. */
    fun encode(): ByteArray =
        Json.encode(linkedMapOf("v" to 1, "a" to address, "p" to port, "fp" to Crypto.toHex(fingerprint))).toByteArray().also(::decode)

    companion object {
        private const val MAX_BYTES = 512
        private val V4 = Regex("(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)(?:\\.(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)){3}")
        private val V6 = Regex("(?=.*:.*:)[0-9a-fA-F:]{2,39}")
        private val HEX64 = Regex("[0-9a-f]{64}")

        private fun check(ok: Boolean, what: String) { if (!ok) throw WebException(what) }

        fun decode(plain: ByteArray): WebCard {
            check(plain.size <= MAX_BYTES, "a card too long")
            val c = try {
                val text = Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                    .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(plain)).toString()
                Json.parseObject(text)
            } catch (_: Exception) {
                throw WebException("an unreadable card")
            }
            check(c.keys == setOf("v", "a", "p", "fp") && whole(c["v"]) == 1, "a card's fields")
            val address = Json.str(c["a"]).orEmpty()
            check(V4.matches(address) || V6.matches(address), "a card's address")
            val port = whole(c["p"]) ?: 0
            check(port in 1..65535, "a card's port")
            val print = Json.str(c["fp"]).orEmpty()
            check(HEX64.matches(print), "a card's fingerprint")
            return WebCard(address, port, unhex(print))
        }

        private fun whole(value: Any?): Int? = (value as? Number)?.takeIf { it.toDouble() == it.toInt().toDouble() }?.toInt()
    }
}

/** What a browser and this phone share: 16 bytes of a QR, 32 once they are paired. All a call needs comes from it. */
class WebKey(private val key: ByteArray) {
    private val token by lazy { derive("box") }

    /** What may write the box, as the server is told it. */
    val writer: String get() = url(token)
    val box: String by lazy { url(MessageDigest.getInstance("SHA-256").digest("contigua-box-v1".toByteArray() + token).copyOf(16)) }

    /** What both proofs sign while neither end knows the other (WEB-6). */
    val invitation: ByteArray get() = derive("invitation")

    /** Whether a browser with this key made up [name]. */
    fun named(name: String): Boolean =
        NAME.matches(name) && MessageDigest.isEqual(name.substring(NONCE).toByteArray(), sign(name.take(NONCE)).toByteArray())

    /** The end of a name that begins with [nonce]. */
    internal fun sign(nonce: String): String = plain(derive("name $nonce")).take(8)
    fun password(name: String): String = plain(derive("password $name")).take(32)

    fun seal(card: WebCard, nonce: ByteArray = Crypto.randomBytes(IV)): ByteArray = nonce + cipher(Cipher.ENCRYPT_MODE, nonce).doFinal(card.encode())

    /** Only the tests open one here; the browser does. Null when it does not open; one that opens and breaks a rule throws. */
    internal fun open(sealed: ByteArray): WebCard? {
        if (sealed.size < IV + TAG) return null
        val plain = try {
            cipher(Cipher.DECRYPT_MODE, sealed.copyOf(IV)).doFinal(sealed, IV, sealed.size - IV)
        } catch (_: GeneralSecurityException) {
            return null
        }
        return WebCard.decode(plain)
    }

    private fun cipher(mode: Int, nonce: ByteArray): Cipher = Cipher.getInstance("AES/GCM/NoPadding").apply {
        init(mode, SecretKeySpec(derive("card"), "AES"), GCMParameterSpec(TAG * 8, nonce))
        updateAAD("contigua-web-card-v1 $box".toByteArray())
    }

    /** HKDF-SHA-256 without salt, for one block of 32 bytes (RFC 5869). */
    internal fun derive(label: String): ByteArray = hmac(hmac(ByteArray(32), key), "contigua-web-v1 $label".toByteArray() + 1)

    companion object {
        private const val NONCE = 16
        private const val IV = 12
        private const val TAG = 16
        private val NAME = Regex("[A-Za-z0-9]{$NONCE}[A-Za-z0-9+/]{8}")

        private fun hmac(key: ByteArray, data: ByteArray): ByteArray =
            Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }.doFinal(data)
        private fun url(bytes: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
        private fun plain(bytes: ByteArray): String = Base64.getEncoder().encodeToString(bytes)
    }
}

/** What the QR holds after the `#`: `k=<key>` (WEB-1). */
object WebInvite {
    private val KEY = Regex("k=([A-Za-z0-9_-]{22})")

    /** Null for anything else, so a stray link does nothing. */
    fun parse(fragment: String?): WebKey? {
        val text = KEY.matchEntire(fragment.orEmpty())?.groupValues?.get(1) ?: return null
        return runCatching { Base64.getUrlDecoder().decode(text) }.getOrNull()?.takeIf { it.size == 16 }?.let(::WebKey)
    }
}

fun unhex(text: String): ByteArray =
    ByteArray(text.length / 2) { text.substring(2 * it, 2 * it + 2).toInt(16).toByte() }

/** Whether [address] is on one of the phone's own networks, given as address and prefix length (WEB-7). A prefix of 0 is no network. */
fun onLink(address: ByteArray, networks: List<Pair<ByteArray, Int>>): Boolean = networks.any { (own, prefix) ->
    own.size == address.size && prefix > 0 && (0 until prefix).all { bit ->
        val shift = 7 - bit % 8
        (own[bit / 8].toInt() shr shift and 1) == (address[bit / 8].toInt() shr shift and 1)
    }
}
