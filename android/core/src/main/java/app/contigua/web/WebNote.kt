package app.contigua.web

import app.contigua.proto.Crypto
import app.contigua.proto.Json
import java.nio.ByteBuffer
import java.nio.charset.CodingErrorAction
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** A browser broke a rule of docs/PROTOCOL.md "Browsers". The message is a closed phrase, never what it sent. */
class WebException(message: String) : Exception(message)

data class WebCandidate(val address: String, val port: Int, val priority: Long)

/** How to reach one end of a connection, and the certificate it will show (WEB-4). */
class WebNote(val ufrag: String, val pwd: String, val fingerprint: ByteArray, val candidates: List<WebCandidate>) {

    /** Plain JSON, checked as the other end will check it. */
    fun encode(): ByteArray {
        val bytes = Json.encode(
            linkedMapOf(
                "v" to 1, "ufrag" to ufrag, "pwd" to pwd, "fp" to Crypto.toHex(fingerprint),
                "c" to candidates.take(MAX_CANDIDATES).map { listOf(it.address, it.port, it.priority) },
            ),
        ).toByteArray(Charsets.UTF_8)
        decode(bytes)
        return bytes
    }

    /**
     * The browser's offer as SDP, for the library alone: SDP never travels. A `.local` name is left out, because the phone
     * could only ask a DNS server for it; the browser calls first and the phone learns its address from the packets. So the
     * list is never declared complete either.
     */
    fun toOffer(): String = buildString {
        fun line(s: String) = append(s).append("\r\n")
        line("v=0"); line("o=- 1 1 IN IP4 127.0.0.1"); line("s=-"); line("t=0 0"); line("a=group:BUNDLE 0")
        line("m=application 9 UDP/DTLS/SCTP webrtc-datachannel"); line("c=IN IP4 0.0.0.0"); line("a=mid:0")
        line("a=ice-ufrag:$ufrag"); line("a=ice-pwd:$pwd")
        line("a=fingerprint:sha-256 " + fingerprint.joinToString(":") { "%02X".format(it.toInt() and 0xFF) })
        line("a=setup:actpass"); line("a=sctp-port:5000"); line("a=max-message-size:65536")
        candidates.filterNot { it.address.endsWith(".local") }.forEachIndexed { i, c -> line("a=candidate:${i + 1} 1 udp ${c.priority} ${c.address} ${c.port} typ host") }
    }

    companion object {
        const val MAX_CANDIDATES = 16
        private const val MAX_BYTES = 4096
        private val FIELDS = setOf("v", "ufrag", "pwd", "fp", "c")
        private val ICE = Regex("[A-Za-z0-9+/]+")
        private val V4 = Regex("(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)(?:\\.(?:25[0-5]|2[0-4]\\d|1?\\d?\\d)){3}")
        private val V6 = Regex("(?=.*:.*:)[0-9a-fA-F:]{2,39}")
        private val MDNS = Regex("[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\\.local")
        private val HEX64 = Regex("[0-9a-f]{64}")

        private fun check(ok: Boolean, what: String) { if (!ok) throw WebException(what) }

        fun decode(plain: ByteArray): WebNote {
            check(plain.size <= MAX_BYTES, "a note too long")
            val n = try {
                val text = Charsets.UTF_8.newDecoder().onMalformedInput(CodingErrorAction.REPORT)
                    .onUnmappableCharacter(CodingErrorAction.REPORT).decode(ByteBuffer.wrap(plain)).toString()
                Json.parseObject(text)
            } catch (_: Exception) {
                throw WebException("an unreadable note")
            }
            check(n.keys == FIELDS && whole(n["v"], 1) == 1L, "a note's fields")
            val ufrag = Json.str(n["ufrag"]).orEmpty()
            val pwd = Json.str(n["pwd"]).orEmpty()
            check(ufrag.length in 4..256 && ICE.matches(ufrag) && pwd.length in 22..256 && ICE.matches(pwd), "a note's ICE name or password")
            val fp = Json.str(n["fp"]).orEmpty()
            check(HEX64.matches(fp), "a note's fingerprint")
            val list = Json.asList(n["c"]) ?: throw WebException("a note's candidates")
            check(list.size <= MAX_CANDIDATES, "a note's candidates")
            return WebNote(ufrag, pwd, unhex(fp), list.map(::candidate))
        }

        private fun candidate(value: Any?): WebCandidate {
            val c = Json.asList(value)
            val address = c?.takeIf { it.size == 3 }?.let { Json.str(it[0]) }.orEmpty()
            check(V4.matches(address) || V6.matches(address) || MDNS.matches(address), "a candidate")
            val port = whole(c!![1], 65535)
            val priority = whole(c[2], Int.MAX_VALUE.toLong())
            check(port != null && priority != null, "a candidate")
            return WebCandidate(address, port!!.toInt(), priority!!)
        }

        private fun whole(value: Any?, max: Long): Long? =
            (value as? Number)?.takeIf { it.toDouble() == it.toLong().toDouble() }?.toLong()?.takeIf { it in 1..max }

        /** What the library described, as a note: UDP on the addresses [keep] accepts, the best first. */
        fun fromSdp(sdp: String, keep: (String) -> Boolean): WebNote {
            fun one(name: String): String = Regex("^a=$name:(.*?)\\r?$", RegexOption.MULTILINE).findAll(sdp)
                .map { it.groupValues[1] }.toSet().singleOrNull() ?: throw WebException("SDP without one $name")
            val print = one("fingerprint").split(" ")
            check(print.size == 2 && print[0].equals("sha-256", ignoreCase = true), "SDP without a SHA-256 fingerprint")
            val candidates = Regex("^a=candidate:(.*?)\\r?$", RegexOption.MULTILINE).findAll(sdp).mapNotNull { m ->
                val f = m.groupValues[1].split(" ")
                val ours = f.size >= 8 && f[1] == "1" && f[2].equals("udp", ignoreCase = true) && f[7] == "host" && keep(f[4])
                if (ours) WebCandidate(f[4], f[5].toInt(), f[3].toLong()) else null
            }.sortedByDescending { it.priority }.take(MAX_CANDIDATES).toList()
            return WebNote(one("ice-ufrag"), one("ice-pwd"), unhex(print[1].replace(":", "").lowercase()), candidates)
        }
    }
}

/** Sealing, as docs/PROTOCOL.md "Notes" gives it (WEB-3). */
object WebSeal {
    /** The address of a note an invitation carries. */
    const val INVITATION = "invitation"
    const val OFFER = "offer"
    const val ANSWER = "answer"
    private const val NONCE = 12
    private const val TAG = 16
    /** nonce ‖ the longest note ‖ tag */
    const val MAX_SEALED = NONCE + 4096 + TAG

    fun seal(key: ByteArray, direction: String, address: String, note: WebNote, nonce: ByteArray = Crypto.randomBytes(NONCE)): ByteArray =
        nonce + cipher(Cipher.ENCRYPT_MODE, key, direction, address, nonce).doFinal(note.encode())

    /** Null when it does not open, which says nothing about why; a note that opens and breaks a rule throws. */
    fun open(key: ByteArray, direction: String, address: String, sealed: ByteArray): WebNote? {
        if (sealed.size < NONCE + TAG || sealed.size > MAX_SEALED) return null
        val plain = try {
            cipher(Cipher.DECRYPT_MODE, key, direction, address, sealed.copyOf(NONCE)).doFinal(sealed, NONCE, sealed.size - NONCE)
        } catch (_: java.security.GeneralSecurityException) {
            return null
        }
        return WebNote.decode(plain)
    }

    private fun cipher(mode: Int, key: ByteArray, direction: String, address: String, nonce: ByteArray): Cipher {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(mode, SecretKeySpec(hkdf(key, "contigua-web-note-v1 $direction"), "AES"), GCMParameterSpec(TAG * 8, nonce))
        cipher.updateAAD("$direction $address".toByteArray(Charsets.UTF_8))
        return cipher
    }

    /** HKDF-SHA-256 without salt, for one block of 32 bytes (RFC 5869). */
    private fun hkdf(key: ByteArray, info: String): ByteArray {
        val prk = hmac(ByteArray(32), key)
        return hmac(prk, info.toByteArray(Charsets.UTF_8) + 1)
    }

    private fun hmac(key: ByteArray, data: ByteArray): ByteArray =
        Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }.doFinal(data)
}

internal fun unhex(text: String): ByteArray =
    ByteArray(text.length / 2) { text.substring(2 * it, 2 * it + 2).toInt(16).toByte() }
