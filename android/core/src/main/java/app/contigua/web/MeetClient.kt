package app.contigua.web

import app.contigua.proto.Json
import java.io.ByteArrayOutputStream
import java.io.Closeable
import java.io.IOException
import java.io.InputStream
import java.net.HttpURLConnection
import java.net.URI
import java.security.MessageDigest
import java.util.Base64

/** The phone's half of docs/MEET.md, over the platform's own HTTPS client. Calls block. */
class MeetClient(private val origin: String) {

    /** The server said no, with its status. */
    class Refused(val status: Int) : IOException("status $status")

    fun offer(invitation: String): ByteArray = call("GET", "/v1/invites/$invitation/offer", null)

    fun answer(invitation: String, sealed: ByteArray) { call("POST", "/v1/invites/$invitation/answer", sealed) }

    fun reply(id: String, sealed: ByteArray) { call("POST", "/v1/replies/$id", sealed) }

    private fun call(method: String, path: String, body: ByteArray?): ByteArray {
        val c = open(path, CALL_MS)
        try {
            c.requestMethod = method
            if (body != null) {
                c.doOutput = true
                c.setFixedLengthStreamingMode(body.size)
                c.setRequestProperty("Content-Type", "application/octet-stream")
                c.outputStream.use { it.write(body) }
            }
            if (c.responseCode !in 200..299) throw Refused(c.responseCode)
            return if (c.responseCode == 204) ByteArray(0) else c.inputStream.use { limited(it) }
        } finally {
            c.disconnect()
        }
    }

    /** One note that came for this phone; [reply] is where its answer goes. */
    class Arrived(val reply: String, val sealed: ByteArray)

    /** The idle connection. [next] waits for a note; closing from another thread ends the wait. */
    inner class Stream(secret: ByteArray) : Closeable {
        private val connection = open("/v1/phone", SILENT_MS).apply {
            setRequestProperty("Authorization", "Bearer ${encode(secret)}")
        }
        private val input: InputStream

        init {
            try {
                if (connection.responseCode != 200) throw Refused(connection.responseCode)
                input = connection.inputStream.buffered()
            } catch (e: IOException) {
                connection.disconnect()
                throw e
            }
        }

        /** Null at the end. A line that is not one of the server's is skipped. */
        fun next(): Arrived? {
            while (true) {
                val line = line() ?: return null
                val m = runCatching { Json.parseObject(line) }.getOrNull() ?: continue
                val reply = Json.str(m["r"])?.takeIf(ID::matches) ?: continue
                val note = runCatching { Base64.getDecoder().decode(Json.str(m["n"])) }.getOrNull() ?: continue
                return Arrived(reply, note)
            }
        }

        private fun line(): String? {
            val out = ByteArrayOutputStream()
            while (true) {
                val b = input.read()
                if (b < 0) return null
                if (b == '\n'.code) return out.toString("UTF-8")
                if (out.size() > MAX_LINE) throw IOException("a line too long")
                out.write(b)
            }
        }

        /** On Android this also ends a [next] that waits; the desktop JVM's client would sit out its timeout. */
        override fun close() = connection.disconnect()
    }

    fun listen(secret: ByteArray): Stream = Stream(secret)

    private fun open(path: String, readMs: Int): HttpURLConnection =
        (URI(origin + path).toURL().openConnection() as HttpURLConnection).apply {
            connectTimeout = CALL_MS
            readTimeout = readMs
            instanceFollowRedirects = false
            useCaches = false
            setRequestProperty("User-Agent", "Contigua")
        }

    companion object {
        private const val CALL_MS = 10_000
        /** The server says something every 4 minutes. */
        private const val SILENT_MS = 5 * 60_000
        private const val MAX_BODY = 8192
        private const val MAX_LINE = 16 * 1024
        val ID = Regex("[A-Za-z0-9_-]{22}")

        fun encode(bytes: ByteArray): String = Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)

        /** This phone's address there: it proves the secret without telling it. */
        fun phoneId(secret: ByteArray): String =
            encode(MessageDigest.getInstance("SHA-256").digest("contigua-meet-v1".toByteArray() + secret).copyOf(16))

        private fun limited(input: InputStream): ByteArray {
            val bytes = input.readNBytes(MAX_BODY + 1)
            if (bytes.size > MAX_BODY) throw IOException("an answer too long")
            return bytes
        }
    }
}

/** What the QR holds: `https://<page>/p#i=<invitation>&k=<key>` (WEB-1). */
class WebInvite(val id: String, val key: ByteArray) {
    companion object {
        /** From the part after the `#`; null for anything else, so a stray link does nothing. */
        fun parse(fragment: String?): WebInvite? {
            val parts = fragment.orEmpty().split("&").map { it.substringBefore("=") to it.substringAfter("=", "") }
            if (parts.size != 2 || parts[0].first != "i" || parts[1].first != "k") return null
            val (id, key) = parts.map { it.second }
            if (!MeetClient.ID.matches(id) || !MeetClient.ID.matches(key)) return null
            val bytes = runCatching { Base64.getUrlDecoder().decode(key) }.getOrNull()?.takeIf { it.size == 16 } ?: return null
            return WebInvite(id, bytes)
        }
    }
}

/** Whether [address] is on one of the phone's own networks, given as address and prefix length (WEB-7). A prefix of 0 is no network. */
fun onLink(address: ByteArray, networks: List<Pair<ByteArray, Int>>): Boolean = networks.any { (own, prefix) ->
    own.size == address.size && prefix > 0 && (0 until prefix).all { bit ->
        val shift = 7 - bit % 8
        (own[bit / 8].toInt() shr shift and 1) == (address[bit / 8].toInt() shr shift and 1)
    }
}
