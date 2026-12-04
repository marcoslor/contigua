package app.contigua.app

import app.contigua.server.ShareStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.InputStream

class ShareIntentTest {

    private val send = ShareIntent.ACTION_SEND
    private val sendMultiple = ShareIntent.ACTION_SEND_MULTIPLE

    @Test
    fun textThatIsALinkIsALink() {
        assertEquals(ShareItem.Text("https://example.com/a?b=1", true),
            ShareIntent.parse(send, "text/plain", "  https://example.com/a?b=1 \n", emptyList<String>()))
    }

    @Test
    fun textHoldingOneLinkIsALink() {
        val item = ShareIntent.parse(send, "text/plain", "Look at this https://example.com/x", emptyList<String>())
        assertEquals(ShareItem.Text("Look at this https://example.com/x", true), item)
    }

    @Test
    fun plainTextAndTwoLinksAreText() {
        assertEquals(ShareItem.Text("hello world", false),
            ShareIntent.parse(send, "text/plain", "hello world", emptyList<String>()))
        assertEquals(false, (ShareIntent.parse(send, "text/plain", "http://a.com http://b.com", emptyList<String>()) as ShareItem.Text).isLink)
        assertEquals(false, (ShareIntent.parse(send, "text/plain", "file:///etc/hosts", emptyList<String>()) as ShareItem.Text).isLink)
    }

    @Test
    fun singleImageStream() {
        assertEquals(ShareItem.Files(listOf("content://x/1"), "image/png"),
            ShareIntent.parse(send, "image/png", null, listOf("content://x/1")))
    }

    @Test
    fun multipleImagesAreCapped() {
        val uris = (1..12).map { "content://x/$it" }
        val item = ShareIntent.parse(sendMultiple, "image/*", null, uris) as ShareItem.Files
        assertEquals(ShareIntent.MAX_FILES, item.streams.size)
        assertEquals(uris.take(10), item.streams)
    }

    /** [SHARE-22] a share with nothing the Mac can take, or another action, is unsupported. */
    @Test
    fun unsupportedShares() {
        assertTrue(ShareIntent.parse(send, "image/jpeg", null, emptyList<String>()) is ShareItem.Unsupported)
        assertTrue(ShareIntent.parse(send, "application/pdf", null, emptyList<String>()) is ShareItem.Unsupported)
        assertTrue(ShareIntent.parse(send, "text/plain", "   ", emptyList<String>()) is ShareItem.Unsupported)
        assertTrue(ShareIntent.parse(sendMultiple, "video/mp4", null, emptyList<String>()) is ShareItem.Unsupported)
        assertTrue(ShareIntent.parse(sendMultiple, "text/plain", "hi", emptyList<String>()) is ShareItem.Unsupported)
        assertTrue(ShareIntent.parse("android.intent.action.VIEW", "text/plain", "hi", emptyList<String>()) is ShareItem.Unsupported)
        assertTrue(ShareIntent.parse(null, "text/plain", "hi", emptyList<String>()) is ShareItem.Unsupported)
    }

    /** [SHARE-22] a PDF, audio, video, a contact, an event or any type is one file. */
    @Test
    fun SHARE_22_everyTypeIsAFile() {
        for (mime in listOf("application/pdf", "audio/mpeg", "video/mp4", "text/x-vcard", "text/vcard",
            "text/calendar", "application/zip", "application/octet-stream", "*/*")) {
            assertEquals(mime, ShareItem.Files(listOf("content://x/1"), mime),
                ShareIntent.parse(send, mime, null, listOf("content://x/1")))
        }
        assertEquals("no type is a generic file", ShareItem.Files(listOf("content://x/1"), ShareIntent.OCTET_STREAM),
            ShareIntent.parse(send, null, null, listOf("content://x/1")))
        assertEquals("the type is normalised", ShareItem.Files(listOf("u"), "application/pdf"),
            ShareIntent.parse(send, " Application/PDF ", null, listOf("u")))
    }

    /** [SHARE-22] SEND_MULTIPLE takes mixed files, up to ten, in order. */
    @Test
    fun SHARE_22_multipleFilesOfAnyTypeAreCapped() {
        val uris = (1..11).map { "content://x/$it" }
        val item = ShareIntent.parse(sendMultiple, "*/*", null, uris) as ShareItem.Files
        assertEquals(uris.take(ShareIntent.MAX_FILES), item.streams)
        assertEquals("*/*", item.mime)
        assertFalse(item.allImages)
        assertEquals(listOf("a"), (ShareIntent.parse(sendMultiple, "application/pdf", null, listOf("a")) as ShareItem.Files).streams)
    }

    /** [SHARE-22] the precedence of a stream next to text. */
    @Test
    fun SHARE_22_streamAndTextPrecedence() {
        val stream = listOf("content://x/1")
        // A text type that carries text is text: a page link next to its thumbnail stays a link.
        assertEquals(ShareItem.Text("https://example.com/page", true),
            ShareIntent.parse(send, "text/plain", "https://example.com/page", stream))
        assertEquals("text/html's plain fallback is the text", ShareItem.Text("Read this", false),
            ShareIntent.parse(send, "text/html", "Read this", stream))
        // A non-text type with a stream is the file, whatever text comes along.
        assertEquals(ShareItem.Files(stream, "image/png"),
            ShareIntent.parse(send, "image/png", "Screenshot caption https://example.com", stream))
        assertEquals(ShareItem.Files(stream, "application/pdf"),
            ShareIntent.parse(send, "application/pdf", "A caption", stream))
        // A text type with no words sends its stream (a .txt or .vcf file).
        assertEquals(ShareItem.Files(stream, "text/plain"), ShareIntent.parse(send, "text/plain", "  ", stream))
        assertEquals(ShareItem.Files(stream, "text/x-vcard"), ShareIntent.parse(send, "text/x-vcard", null, stream))
        // No stream: text is text whatever the type says.
        assertEquals(ShareItem.Text("hello", false), ShareIntent.parse(send, "text/html", "hello", emptyList<String>()))
        assertEquals(ShareItem.Text("hello", false), ShareIntent.parse(send, "application/pdf", "hello", emptyList<String>()))
    }

    /** [SHARE-22] each file keeps its own type; a wildcard is never sent. */
    @Test
    fun SHARE_22_eachFileResolvesItsOwnType() {
        assertEquals("application/pdf", ShareIntent.fileMime("application/pdf", "*/*"))
        assertEquals("image/heic", ShareIntent.fileMime("IMAGE/HEIC", "image/*"))
        assertEquals("the intent's type when the provider has none", "audio/mpeg", ShareIntent.fileMime(null, "audio/mpeg"))
        assertEquals(ShareIntent.OCTET_STREAM, ShareIntent.fileMime(null, "*/*"))
        assertEquals(ShareIntent.OCTET_STREAM, ShareIntent.fileMime(null, "image/*"))
        assertEquals(ShareIntent.OCTET_STREAM, ShareIntent.fileMime("", ""))
        assertEquals(ShareIntent.OCTET_STREAM, ShareIntent.fileMime("pdf", null))
        assertEquals(ShareIntent.OCTET_STREAM, ShareIntent.fileMime("text/", "/plain"))
        assertEquals("video/mp4", ShareIntent.fileMime("not a type", "video/mp4"))
        assertEquals("image-1", ShareIntent.fallbackName("image/png", 0))
        assertEquals("file-3", ShareIntent.fallbackName("application/pdf", 2))
    }

    /** [SHARE-22] the toasts: one file, N images (all images), N files (anything else). */
    @Test
    fun SHARE_22_toastsCountImagesOrFiles() {
        val ok = ShareStatus.OK
        assertEquals("Sent to your Mac", ShareIntent.message(ok, ShareItem.Files(listOf("1"), "application/pdf")))
        assertEquals("Sent to your Mac", ShareIntent.message(ok, ShareItem.Files(listOf("1"), "image/png")))
        assertEquals("Sent 3 images to your Mac", ShareIntent.message(ok, ShareItem.Files(listOf("1", "2", "3"), "image/*")))
        assertEquals("Sent 2 files to your Mac", ShareIntent.message(ok, ShareItem.Files(listOf("1", "2"), "*/*")))
        assertEquals("Sent 2 files to your Mac", ShareIntent.message(ok, ShareItem.Files(listOf("1", "2"), "video/mp4")))
        assertEquals("Too large to send (max 50 MB)",
            ShareIntent.message(ShareStatus.TOO_LARGE, ShareItem.Files(listOf("1"), "video/mp4")))
    }

    @Test
    fun oversizedTextIsTooLarge() {
        val item = ShareIntent.parse(send, "text/plain", "x".repeat(1_048_577), emptyList<String>())
        assertEquals(ShareStatus.TOO_LARGE, ShareDispatch.send(item, emptyList(), RecordingTarget()))
    }

    @Test
    fun noSessionMeansNoMacConnected() {
        val item = ShareItem.Text("hi", false)
        val target = RecordingTarget(status = ShareStatus.NO_SESSION)
        assertEquals("No Mac connected", ShareIntent.message(ShareDispatch.send(item, emptyList(), target), item))
    }

    /**
     * A share with no shell service bound is the phone's own missing Shizuku,
     * not a Mac that went away: the toast names the fix on this phone
     * (CONV-AND-03, misses.md M4).
     */
    @Test
    fun aShareWithNoShellSaysShizukuIsNeeded() {
        val item = ShareItem.Text("hi", false)
        val unbound = ShareDispatch.send(item, emptyList(), null)
        assertNotEquals(ShareStatus.NO_SESSION, unbound)
        assertEquals("Start Shizuku to send to your Mac.", ShareIntent.message(unbound, item))
    }

    @Test
    fun noSessionClosesOpenedImages() {
        val input = TrackingStream()
        val item = ShareItem.Files(listOf("content://x/1"), "image/png")
        assertNotEquals(ShareStatus.OK, ShareDispatch.send(item, listOf(OpenedFile("a.png", "image/png", 3, input)), null))
        assertTrue(input.closed)
    }

    @Test
    fun imagesAreSentInOrderAndReportedSizeIsChecked() {
        val target = RecordingTarget()
        val item = ShareItem.Files(listOf("1", "2"), "image/*")
        val images = listOf(OpenedFile("a.png", "image/png", 3, ByteArrayInputStream(byteArrayOf(1))),
            OpenedFile("b.jpg", "image/jpeg", null, ByteArrayInputStream(byteArrayOf(2))))
        assertEquals(ShareStatus.OK, ShareDispatch.send(item, images, target))
        assertEquals(listOf("a.png", "b.jpg"), target.files)
        val huge = listOf(OpenedFile("c.png", "image/png", 52_428_801, ByteArrayInputStream(byteArrayOf())))
        assertEquals(ShareStatus.TOO_LARGE, ShareDispatch.send(item, huge, target))
        assertEquals(2, target.files.size)
    }

    /** [SHARE-15] a large or unsized image share says it is on its way at once. */
    @Test
    fun aLargeImageShareSaysItIsSendingAtOnce() {
        val one = ShareItem.Files(listOf("1"), "image/png")
        assertEquals("Sending to your Mac…", ShareIntent.sendingToast(one, listOf(5L * 1024 * 1024)))
        assertEquals("Sending to your Mac…", ShareIntent.sendingToast(one, listOf(ShareIntent.LARGE_FILE_BYTES)))
        assertEquals("a size the provider did not report may be large",
            "Sending to your Mac…", ShareIntent.sendingToast(one, listOf(null)))
        val two = ShareItem.Files(listOf("1", "2"), "image/*")
        assertEquals("the total counts", "Sending to your Mac…",
            ShareIntent.sendingToast(two, listOf(600L * 1024, 600L * 1024)))
    }

    /** [SHARE-15] a small image, text, an empty share or one over 50 MB has no sending toast. */
    @Test
    fun smallImagesTextAndOversizeSharesHaveNoSendingToast() {
        val one = ShareItem.Files(listOf("1"), "image/png")
        assertNull(ShareIntent.sendingToast(one, listOf(200L * 1024)))
        assertNull(ShareIntent.sendingToast(one, emptyList()))
        assertNull(ShareIntent.sendingToast(one, listOf(52_428_801L)))
        assertNull(ShareIntent.sendingToast(ShareItem.Text("hi", false), listOf(null)))
        assertNull(ShareIntent.sendingToast(ShareItem.Unsupported("x"), listOf(null)))
    }

    /** [SHARE-15] [SHARE-22] any large or unsized file share says it is on its way; a small one or one over 50 MB does not. */
    @Test
    fun SHARE_15_aLargeFileOfAnyTypeSaysItIsSendingAtOnce() {
        for (mime in listOf("application/pdf", "video/mp4", "audio/mpeg", "application/zip")) {
            val one = ShareItem.Files(listOf("1"), mime)
            assertEquals(mime, "Sending to your Mac…", ShareIntent.sendingToast(one, listOf(ShareIntent.LARGE_FILE_BYTES)))
            assertEquals(mime, "Sending to your Mac…", ShareIntent.sendingToast(one, listOf(null)))
            assertNull(mime, ShareIntent.sendingToast(one, listOf(ShareIntent.LARGE_FILE_BYTES - 1)))
            assertNull(mime, ShareIntent.sendingToast(one, listOf(52_428_801L)))
        }
        val mixed = ShareItem.Files(listOf("1", "2"), "*/*")
        assertEquals("Sending to your Mac…", ShareIntent.sendingToast(mixed, listOf(700L * 1024, 400L * 1024)))
    }

    /** [SHARE-22] non-image files are sent in order with their own types. */
    @Test
    fun SHARE_22_filesAreSentInOrderWithTheirTypes() {
        val target = RecordingTarget()
        val item = ShareItem.Files(listOf("1", "2", "3"), "*/*")
        val files = listOf(OpenedFile("a.pdf", "application/pdf", 3, ByteArrayInputStream(byteArrayOf(1))),
            OpenedFile("b.vcf", "text/x-vcard", 1, ByteArrayInputStream(byteArrayOf(2))),
            OpenedFile("c.mp4", "video/mp4", null, ByteArrayInputStream(byteArrayOf(3))))
        assertEquals(ShareStatus.OK, ShareDispatch.send(item, files, target))
        assertEquals(listOf("a.pdf", "b.vcf", "c.mp4"), target.files)
        assertEquals(listOf("application/pdf", "text/x-vcard", "video/mp4"), target.mimes)
    }

    /** [SHARE-15] every status but OK leaves the failure notification. */
    @Test
    fun everyFailureLeavesANotificationAndSuccessDoesNot() {
        assertFalse(ShareIntent.notifiesFailure(ShareStatus.OK))
        for (status in listOf(ShareStatus.NO_SESSION, ShareStatus.TOO_LARGE, ShareStatus.FAILED, ShareStatus.NO_SHELL)) {
            assertTrue("status $status", ShareIntent.notifiesFailure(status))
        }
        assertEquals("Couldn't send to your Mac", ShareIntent.FAILED_TITLE)
    }

    private class RecordingTarget(val status: Int = ShareStatus.OK) : ShareTarget {
        val files = mutableListOf<String>()
        val mimes = mutableListOf<String>()
        override fun text(text: String): Int = status
        override fun file(name: String, mime: String, input: InputStream): Int {
            files += name
            mimes += mime
            return status
        }
    }

    private class TrackingStream : InputStream() {
        var closed = false
        override fun read(): Int = -1
        override fun close() { closed = true }
    }
}
