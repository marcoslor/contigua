package app.contigua.web

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.IOException
import java.net.InetSocketAddress
import java.util.Base64
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors

/** WEB-3, WEB-10, WEB-11: the phone's half of docs/MEET.md. */
class MeetClientTest {
    private val asked = CopyOnWriteArrayList<String>()
    @Volatile private var serve: (HttpExchange) -> Unit = { it.answer(200) }
    private val threads = Executors.newCachedThreadPool()
    private val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply {
        executor = threads
        createContext("/") { x ->
            val body = x.requestBody.readBytes()
            asked += "${x.requestMethod} ${x.requestURI} ${x.requestHeaders.getFirst("Authorization") ?: "-"} ${String(body)}"
            serve(x)
        }
        start()
    }
    private val client = MeetClient("http://127.0.0.1:${server.address.port}")
    private val id = "i".repeat(22)

    private fun HttpExchange.answer(status: Int, body: ByteArray = ByteArray(0)) {
        sendResponseHeaders(status, if (body.isEmpty()) -1 else body.size.toLong())
        if (body.isNotEmpty()) responseBody.write(body)
        close()
    }

    @After
    fun stop() {
        server.stop(0)
        threads.shutdownNow()
    }

    @Test
    fun oneMeetingByInvitation() {
        serve = { it.answer(200, "sealed".toByteArray()) }
        assertArrayEquals("sealed".toByteArray(), client.offer(id))
        serve = { it.answer(204) }
        client.answer(id, "mine".toByteArray())
        client.reply(id, "again".toByteArray())
        assertEquals(listOf("GET /v1/invites/$id/offer - ", "POST /v1/invites/$id/answer - mine", "POST /v1/replies/$id - again"), asked.toList())
    }

    @Test
    fun aRefusalAndTooMuchAreErrors() {
        serve = { it.answer(409) }
        assertEquals(409, assertThrows(MeetClient.Refused::class.java) { client.offer(id) }.status)
        serve = { it.responseHeaders.add("Location", "http://127.0.0.1:1/"); it.answer(302) }
        assertEquals("nothing is followed elsewhere", 302, assertThrows(MeetClient.Refused::class.java) { client.offer(id) }.status)
        serve = { x -> runCatching { x.answer(200, ByteArray(8193)) } }
        assertThrows(IOException::class.java) { client.offer(id) }
    }

    @Test
    fun theStreamGivesNotesAndSkipsTheRest() {
        val note = Base64.getEncoder().encodeToString(byteArrayOf(1, 2))
        serve = { x ->
            x.sendResponseHeaders(200, 0)
            x.responseBody.write("\n{\"r\":\"$id\",\"n\":\"$note\"}\nnonsense\n{\"r\":\"../\",\"n\":\"$note\"}\n\n{\"r\":\"$id\",\"n\":\"$note\"}\n".toByteArray())
            x.close()
        }
        client.listen(ByteArray(32) { 5 }).use { stream ->
            repeat(2) {
                val got = stream.next()!!
                assertEquals(id, got.reply)
                assertArrayEquals(byteArrayOf(1, 2), got.sealed)
            }
            assertNull(stream.next())
        }
        assertEquals("GET /v1/phone Bearer ${MeetClient.encode(ByteArray(32) { 5 })} ", asked.single())
    }

    /** The server derives the same one (meet/server.go, boxID). */
    @Test
    fun thePhonesIdComesFromItsSecret() = assertEquals("P8Xmt0tWLg_GBK4HlXEOVw", MeetClient.phoneId(ByteArray(32) { 5 }))
}
