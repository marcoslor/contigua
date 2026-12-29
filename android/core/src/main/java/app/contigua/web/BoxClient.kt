package app.contigua.web

import java.io.IOException
import java.net.HttpURLConnection
import java.net.URI

/** The phone's three requests of docs/MEET.md, over the platform's own HTTPS client. Calls block. */
class BoxClient(private val origin: String) {

    /** The server said no, with its status. */
    class Refused(val status: Int) : IOException("status $status")

    /** The answer to a scan, for a box that is still empty. */
    fun leave(key: WebKey, card: WebCard) = call("POST", key, key.seal(card))

    fun replace(key: WebKey, card: WebCard) = call("PUT", key, key.seal(card))

    fun remove(key: WebKey) = call("DELETE", key, null)

    private fun call(method: String, key: WebKey, body: ByteArray?) {
        val c = URI("$origin/v1/boxes/${key.box}").toURL().openConnection() as HttpURLConnection
        try {
            c.connectTimeout = CALL_MS
            c.readTimeout = CALL_MS
            c.instanceFollowRedirects = false
            c.useCaches = false
            c.requestMethod = method
            c.setRequestProperty("User-Agent", "Contigua")
            c.setRequestProperty("Authorization", "Bearer ${key.writer}")
            if (body != null) {
                c.doOutput = true
                c.setFixedLengthStreamingMode(body.size)
                c.setRequestProperty("Content-Type", "application/octet-stream")
                c.outputStream.use { it.write(body) }
            }
            if (c.responseCode !in 200..299) throw Refused(c.responseCode)
        } finally {
            c.disconnect()
        }
    }

    private companion object { const val CALL_MS = 10_000 }
}
