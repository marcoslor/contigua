package app.contigua.app

import app.contigua.server.PageShareStatus
import app.contigua.server.ShareStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** [SHARE-39] which Mac a share goes to, what the sheet lists, and what is said after. */
class SendTargetTest {

    private val studio = ConnectedMac("c1", "Studio Mac")
    private val book = ConnectedMac("c2", "MacBook")
    private val mini = ConnectedMac("c3", "Mini")
    private val names = mapOf("c1" to "Studio Mac", "c2" to "MacBook", "c3" to "Mini")

    @Test
    fun `SHARE-39 with no Mac or one nothing asks`() {
        assertEquals(SendTarget.Nobody, SendTarget.decide(emptyList()))
        assertEquals(SendTarget.To(studio, saysName = false), SendTarget.decide(listOf(studio)))
    }

    @Test
    fun `SHARE-39 two or three connected Macs ask`() {
        assertEquals(SendTarget.Ask(listOf(studio, book)), SendTarget.decide(listOf(studio, book)))
        assertEquals(SendTarget.Ask(listOf(studio, book, mini)), SendTarget.decide(listOf(studio, book, mini)))
    }

    @Test
    fun `SHARE-39 a named Mac gets it without asking`() {
        assertEquals(SendTarget.To(book, saysName = true), SendTarget.decide(listOf(studio, book), "c2", names::get))
        assertEquals(SendTarget.To(book, saysName = false), SendTarget.decide(listOf(book), "c2", names::get))
    }

    /** The one left connected must never get what was meant for another. */
    @Test
    fun `SHARE-39 a named Mac that left is said and nothing goes to another`() {
        assertEquals(SendTarget.Gone("MacBook"), SendTarget.decide(listOf(studio), "c2", names::get))
        assertEquals(SendTarget.Gone("MacBook"), SendTarget.decide(emptyList(), "c2", names::get))
        assertEquals("a forgotten Mac has no name", SendTarget.Nobody, SendTarget.decide(emptyList(), "c9", names::get))
    }

    @Test
    fun `SHARE-39 the Mac used last is on top`() {
        val all = listOf(studio, book, mini)
        assertEquals(listOf(book, mini, studio), SendTarget.rows(all, listOf("c2", "c3", "c1")))
        assertEquals("nothing known: the last to connect", listOf(mini, book, studio), SendTarget.rows(all, emptyList()))
        assertEquals("a Mac the shell did not name goes last", listOf(studio, mini, book), SendTarget.rows(all, listOf("c1")))
        assertEquals("a Mac that left has no row", listOf(studio), SendTarget.rows(listOf(studio), listOf("c2", "c1")))
    }

    @Test
    fun `SHARE-39 the sentences name the Mac only when asked to`() {
        val link = ShareItem.Text("https://example.com", isLink = true)
        val files = ShareItem.Files(listOf("a", "b"), "image/png")
        assertEquals("Opening on your Mac", ShareIntent.message(ShareStatus.OK, link))
        assertEquals("Opening on MacBook", ShareIntent.message(ShareStatus.OK, link, "MacBook"))
        assertEquals("Sent 2 images to MacBook", ShareIntent.message(ShareStatus.OK, files, "MacBook"))
        assertEquals("No Mac connected", ShareIntent.message(ShareStatus.NO_SESSION, link))
        assertEquals("MacBook isn't connected", ShareIntent.message(ShareStatus.NO_SESSION, link, "MacBook"))
        assertEquals("Couldn't send to MacBook", ShareIntent.message(ShareStatus.FAILED, link, "MacBook"))
    }

    @Test
    fun `SHARE-39 the tile names the picked Mac and says nothing while it asks`() {
        assertNull(SendPageTile.message(PageShareStatus.CHOOSE))
        assertEquals("Sent to MacBook", SendPageTile.message(pageStatus(ShareStatus.OK), "MacBook"))
        assertEquals("MacBook isn't connected", SendPageTile.message(pageStatus(ShareStatus.NO_SESSION), "MacBook"))
        assertEquals("Couldn't send to MacBook", SendPageTile.message(pageStatus(ShareStatus.TOO_LARGE), "MacBook"))
        assertEquals(SendPageTile.NO_SHELL, SendPageTile.message(pageStatus(ShareStatus.NO_SHELL), "MacBook"))
    }
}
