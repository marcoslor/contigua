package app.contigua.web

import com.sun.net.httpserver.HttpExchange
import com.sun.net.httpserver.HttpServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Test
import java.io.IOException
import java.net.InetSocketAddress
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors

/** WEB-3, WEB-10: the phone's half of docs/MEET.md. */
class BoxClientTest {
    private val asked = CopyOnWriteArrayList<String>()
    @Volatile private var serve: (HttpExchange) -> Unit = { it.answer(204) }
    @Volatile private var last = ByteArray(0)
    private val threads = Executors.newCachedThreadPool()
    private val server = HttpServer.create(InetSocketAddress("127.0.0.1", 0), 0).apply {
        executor = threads
        createContext("/") { x ->
            val body = x.requestBody.readBytes()
            asked += "${x.requestMethod} ${x.requestURI} ${x.requestHeaders.getFirst("Authorization") ?: "-"} ${body.size}"
            last = body
            serve(x)
        }
        start()
    }
    private val client = BoxClient("http://127.0.0.1:${server.address.port}")
    private val key = WebKey(ByteArray(32) { 5 })
    private val card = WebCard("192.168.1.20", 47123, ByteArray(32) { 6 })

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
    fun aCardIsLeftReplacedAndTakenAway() {
        client.leave(key, card)
        assertEquals("sealed for that box", card.address, key.open(last)!!.address)
        client.replace(key, card)
        client.remove(key)
        val to = "/v1/boxes/${key.box} Bearer ${key.writer}"
        assertEquals(listOf("POST $to", "PUT $to", "DELETE $to"), asked.map { it.substringBeforeLast(' ') })
        assertEquals("0", asked.last().substringAfterLast(' '))
    }

    @Test
    fun aRefusalIsAnErrorAndNothingIsFollowedElsewhere() {
        serve = { it.answer(409) }
        assertEquals(409, assertThrows(BoxClient.Refused::class.java) { client.leave(key, card) }.status)
        serve = { it.responseHeaders.add("Location", "http://127.0.0.1:1/"); it.answer(302) }
        assertEquals(302, assertThrows(BoxClient.Refused::class.java) { client.replace(key, card) }.status)
        server.stop(0)
        assertThrows(IOException::class.java) { client.remove(key) }
    }
}
