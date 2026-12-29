package app.contigua.server

import java.util.concurrent.CopyOnWriteArrayList
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.File

/** SHARE-37: the phone shares its own file with an app's open window, or says why it can't. */
class FsShareTest : SessionFixture() {
    @get:Rule val folder = TemporaryFolder()

    private val app = "com.example.app"
    private val way = "$app/$app.Picker"
    private val shortcut = "+351 900"
    @Volatile private var listed = listOf(PhoneChat(app, shortcut, "Ana", way))
    private val chats = object : ShareChats {
        override fun of(pkg: String?, mime: String) = listed
        override fun picture(pkg: String, id: String, px: Int?): String? = null
    }
    private val offers = CopyOnWriteArrayList<List<Any?>>()
    @Volatile
    private var starts = true
    private lateinit var photo: File

    private val landing = object : DropLanding {
        override fun land(file: File, mime: String, target: String?, way: String?, shortcut: String?, index: Int, count: Int, displayId: Int?) =
            error("a file of the phone never lands")

        override fun offer(file: File, mime: String, target: String, way: String, shortcut: String?, displayId: Int): Boolean {
            offers += listOf(file.name, mime, target, way, shortcut, displayId > 0)
            return starts
        }
    }

    @Before fun aPhoto() {
        photo = File(folder.newFolder("DCIM", "Camera"), "one.jpg").apply { writeText("jpeg") }
    }

    private fun share(vararg more: Pair<String, Any?>): Map<String, Any?> {
        send(mapOf("t" to "fs.share", "id" to 4, "path" to "DCIM/Camera/one.jpg", "mime" to "image/jpeg",
                   "target" to app, "way" to way) + more)
        return readUntil("fs.result")
    }

    private fun start(window: Boolean = true) {
        connect(shareChats = chats, dropLanding = landing, filesRoot = folder.root)
        platform.apps = listOf(AppEntry(app, "Chat", "$app/.Main", multi = false))
        if (window) {
            open(1, app)
            readUntil("window.opened")
        }
    }

    private fun refused(code: String, vararg more: Pair<String, Any?>) {
        val result = share(*more)
        assertEquals(false, result["ok"])
        assertEquals(code, result["code"])
        assertTrue("nothing was shared", offers.isEmpty())
    }

    @Test
    fun `SHARE-37 the phone shares its own file in the app's window, for one chat or none`() {
        start()
        assertEquals(true, share()["ok"])
        assertEquals(true, share("chat" to ChatId.of(app, shortcut))["ok"])
        assertEquals(listOf(listOf("one.jpg", "image/jpeg", app, way, null, true),
                            listOf("one.jpg", "image/jpeg", app, way, shortcut, true)), offers)
        assertEquals("the photo is as it was", "jpeg", photo.readText())
    }

    @Test
    fun `SHARE-37 what is gone or changed is refused, never swapped`() {
        start()
        refused("fs_not_found", "path" to "DCIM/Camera/two.jpg")
        refused("fs_stale", "etag" to "0".repeat(32))
        refused("fs_denied", "path" to "../one.jpg")
        refused("fs_denied", "path" to "DCIM/Camera")
        listed = emptyList()
        refused("chat_gone", "chat" to ChatId.of(app, shortcut))
    }

    @Test
    fun `SHARE-37 a malformed request is refused`() {
        start()
        refused("bad_request", "target" to "a b")
        refused("bad_request", "way" to "com.example.other/com.example.other.Send")
        refused("bad_request", "way" to null)
        refused("bad_request", "mime" to "image")
        refused("bad_request", "chat" to shortcut)
    }

    @Test
    fun `SHARE-37 without the app's window nothing opens on the phone's own screen`() {
        start(window = false)
        refused("no_window")
    }

    @Test
    fun `SHARE-37 a share that did not start says so`() {
        start()
        starts = false
        assertEquals("failed", share()["code"])
    }
}
