package app.contigua.server

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * [SHARE-21] Paste from Phone: one read of the phone's clipboard, answered
 * once, that never turns the background sync on and never changes the clip.
 * The pure read over fake ports; [ClipPullSessionTest] drives the real session.
 */
class ClipPullTest {

    /** A clipboard that counts every read and refuses every write. */
    private class Port(
        @JvmField var text: ClipText? = null,
        var image: ClipImage? = null,
        var sensitiveMark: Boolean = false,
        override val readable: Boolean = true,
    ) : ClipboardPort, ClipboardImagePort {
        var textReads = 0
        var imageReads = 0
        var descriptionReads = 0
        var writes = 0
        var listens = 0

        override fun getText(): ClipText? {
            textReads++
            return text
        }

        override fun readImage(): ClipImage? {
            imageReads++
            return image
        }

        override fun primaryIsSensitive(): Boolean {
            descriptionReads++
            return sensitiveMark
        }

        override fun setText(text: String) {
            writes++
        }

        override fun listen(onChange: () -> Unit): ClipRegistration {
            listens++
            return ClipRegistration(onChange)
        }

        override fun stop(registration: ClipRegistration?) = Unit
    }

    private val both = ClipPullRequest(seq = 1, text = true, image = true)
    private val png = ClipImage(byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47), "image/png")

    @Test
    fun `SHARE-21 a text copy answers text and is read once`() {
        val port = Port(text = ClipText("synthetic-pulled-text"))

        val answer = clipPullRead(both, port, port)

        assertEquals(ClipPullAnswer.Text("synthetic-pulled-text"), answer)
        assertEquals(1, port.textReads)
        assertEquals("text wins: the image was read too", 0, port.imageReads)
        assertEquals(0, port.writes)
        assertEquals(0, port.listens)
    }

    @Test
    fun `SHARE-21 an image copy answers image with its bytes and mime`() {
        val port = Port(image = png.copy(mime = "IMAGE/PNG"))

        val answer = clipPullRead(both, port, port)

        assertTrue("$answer", answer is ClipPullAnswer.Image)
        val image = (answer as ClipPullAnswer.Image).image
        assertArrayEquals(png.bytes, image.bytes)
        assertEquals("image/png", image.mime)
        assertEquals(ClipPullKinds.IMAGE, answer.kind)
        assertEquals(0, port.writes)
    }

    @Test
    fun `SHARE-21 the sensitive mark answers sensitive before any content is read`() {
        val port = Port(text = ClipText("synthetic-secret"), image = png, sensitiveMark = true)

        val answer = clipPullRead(both, port, port)

        assertEquals(ClipPullAnswer.Refused(ClipPullKinds.SENSITIVE), answer)
        assertEquals("a sensitive clip's text was read", 0, port.textReads)
        assertEquals("a sensitive clip's image was read", 0, port.imageReads)
    }

    @Test
    fun `SHARE-21 a text marked sensitive on the item is refused too`() {
        val port = Port(text = ClipText("synthetic-secret", sensitive = true), image = png)

        assertEquals(ClipPullAnswer.Refused(ClipPullKinds.SENSITIVE), clipPullRead(both, port, port))
        assertEquals("the image was read after a sensitive text", 0, port.imageReads)
    }

    @Test
    fun `SHARE-21 an empty clipboard answers none`() {
        val port = Port()

        assertEquals(ClipPullAnswer.Refused(ClipPullKinds.NONE), clipPullRead(both, port, port))
        assertEquals(ClipPullAnswer.Refused(ClipPullKinds.NONE),
            clipPullRead(both, Port(text = ClipText("")), null))
    }

    @Test
    fun `SHARE-21 a kind the Mac did not ask for is none`() {
        val textOnly = Port(text = ClipText("synthetic-text"))
        val imageOnly = Port(image = png)

        assertEquals(ClipPullAnswer.Refused(ClipPullKinds.NONE),
            clipPullRead(both.copy(text = false), textOnly, textOnly))
        assertEquals(0, textOnly.textReads)
        assertEquals(ClipPullAnswer.Refused(ClipPullKinds.NONE),
            clipPullRead(both.copy(image = false), imageOnly, imageOnly))
        assertEquals(0, imageOnly.imageReads)
    }

    @Test
    fun `SHARE-21 an image that is not PNG or JPEG is none`() {
        val port = Port(image = png.copy(mime = "image/webp"))

        assertEquals(ClipPullAnswer.Refused(ClipPullKinds.NONE), clipPullRead(both, port, port))
    }

    @Test
    fun `SHARE-21 over the caps answers too_large and never truncates`() {
        val longText = Port(text = ClipText("x".repeat(ClipSync.MAX_BYTES + 1)))
        assertEquals(ClipPullAnswer.Refused(ClipPullKinds.TOO_LARGE), clipPullRead(both, longText, longText))

        val atCap = Port(text = ClipText("x".repeat(ClipSync.MAX_BYTES)))
        assertEquals(ClipPullKinds.TEXT, clipPullRead(both, atCap, atCap).kind)

        val bigImage = Port(image = ClipImage(ByteArray(ClipImagePolicy.MAX_BYTES + 1), "image/png"))
        assertEquals(ClipPullAnswer.Refused(ClipPullKinds.TOO_LARGE), clipPullRead(both, bigImage, bigImage))
    }

    @Test
    fun `SHARE-21 a reader that may not read answers unavailable without reading`() {
        val off = Port(text = ClipText("synthetic-copy"), image = png, readable = false)

        assertEquals(ClipPullAnswer.Refused(ClipPullKinds.UNAVAILABLE), clipPullRead(both, off, off))
        assertEquals(0, off.textReads)
        assertEquals(0, off.imageReads)
        assertEquals(0, off.descriptionReads)
        assertEquals(ClipPullAnswer.Refused(ClipPullKinds.UNAVAILABLE), clipPullRead(both, null, null))
    }

    @Test
    fun `SHARE-21 the request needs a positive integer seq and takes both kinds by default`() {
        assertEquals(ClipPullRequest(4, text = true, image = true), ClipPullRequest.parse(mapOf("seq" to 4L)))
        assertEquals(ClipPullRequest(5, text = true, image = false),
            ClipPullRequest.parse(mapOf("seq" to 5L, "image" to false)))
        assertNull(ClipPullRequest.parse(mapOf()))
        assertNull(ClipPullRequest.parse(mapOf("seq" to 0L)))
        assertNull(ClipPullRequest.parse(mapOf("seq" to -3L)))
        assertNull(ClipPullRequest.parse(mapOf("seq" to 1.5)))
        assertNull(ClipPullRequest.parse(mapOf("seq" to "1")))
    }

    @Test
    fun `SHARE-21 an answer never prints the clip`() {
        val text = ClipPullAnswer.Text("synthetic-private-words").toString()
        assertFalse(text, text.contains("synthetic-private-words"))
        assertTrue(text, text.contains("23 bytes"))
    }

    @Test
    fun `SHARE-27 a copy pull names its window, and copy without a stream is refused`() {
        assertEquals(ClipPullRequest(6, text = true, image = true, copyStream = 2),
            ClipPullRequest.parse(mapOf("seq" to 6L, "copy" to true, "stream" to 2L)))
        assertEquals(ClipPullRequest(7, text = true, image = true),
            ClipPullRequest.parse(mapOf("seq" to 7L, "copy" to false, "stream" to 2L)))
        assertNull(ClipPullRequest.parse(mapOf("seq" to 8L, "copy" to true)))
        assertNull(ClipPullRequest.parse(mapOf("seq" to 8L, "copy" to true, "stream" to 0L)))
        assertNull(ClipPullRequest.parse(mapOf("seq" to 8L, "copy" to true, "stream" to 1.5)))
    }
}
