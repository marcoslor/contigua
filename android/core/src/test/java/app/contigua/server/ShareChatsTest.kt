package app.contigua.server

import app.contigua.server.DropPolicy.Rejected
import app.contigua.proto.Frames
import app.contigua.proto.TouchPayload
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** [SHARE-28] The phone's share list: every app or one, and its chats only when the Mac asks. */
class ShareChatsTest : SessionFixture() {

    private val app = "com.example.chat"
    private val other = "com.example.mail"
    private val picker = "$app/$app.Picker"
    private val phone = "+15550100"
    private val logs = CopyOnWriteArrayList<String>()
    private val asked = CopyOnWriteArrayList<String?>()

    private val ways = ShareWays { pkg, _, _ ->
        asked += pkg
        listOf(ShareWay(picker, "Chat"), ShareWay("$other/$other.Send", "Mail")).filter { pkg == null || it.pkg == pkg }
    }

    private var listed = listOf(
        PhoneChat(app, phone, "Ana", picker),
        PhoneChat(app, phone, "Ana", picker),
        // A chat of a screen that does not take this file.
        PhoneChat(app, "photos-only", "Bruno", "$app/$app.Photos"),
    )
    private val reads = CopyOnWriteArrayList<String?>()
    /** Closed by a test that needs a slow phone. */
    private var gate = CountDownLatch(0)
    private val chats = object : ShareChats {
        override fun of(pkg: String?, mime: String): List<PhoneChat> {
            reads += pkg
            return listed.filter { pkg == null || it.pkg == pkg }
        }
        override fun picture(pkg: String, id: String, px: Int?): String? {
            gate.await(5, TimeUnit.SECONDS)
            return "png-$px".takeIf { listed.any { it.pkg == pkg && it.id == id } }
        }
    }

    private fun start() = connect(log = { logs += it }, shareWays = ways, shareChats = chats)

    private fun ask(vararg fields: Pair<String, Any?>): Map<String, Any?> {
        send(mapOf("t" to "share.ways", "seq" to 7, "mime" to "image/png") + fields)
        return readUntil("share.ways")
    }

    @Test
    fun SHARE_28_noPackageListsEveryAppThatTakesTheFile() {
        start()
        val reply = ask()
        assertEquals(listOf<String?>(null), asked.toList())
        assertEquals(
            listOf(mapOf("id" to picker, "label" to "Chat", "pkg" to app),
                   mapOf("id" to "$other/$other.Send", "label" to "Mail", "pkg" to other)),
            reply["ways"],
        )
    }

    /** Chats are personal: the phone does not even read them until the Mac's switch asks. */
    @Test
    fun SHARE_28_chatsAreNeitherReadNorSentUnasked() {
        start()
        assertFalse(ask().containsKey("chats"))
        assertFalse(ask("chats" to false).containsKey("chats"))
        assertTrue(reads.isEmpty())
    }

    @Test
    fun SHARE_28_aChatIsListedOnceUnderAScreenThatTakesTheFile() {
        start()
        val reply = ask("pkg" to app, "chats" to true)
        assertEquals(
            listOf(mapOf("id" to ChatId.of(app, phone), "label" to "Ana", "pkg" to app, "way" to picker)),
            reply["chats"],
        )
    }

    /** A shortcut id can be a phone number: neither it nor a name reaches the wire id or the log. */
    @Test
    fun SHARE_28_theShortcutIdStaysOnThePhoneAndTheLogHoldsCountsOnly() {
        start()
        assertFalse(ask("chats" to true).toString().contains("5550100"))
        assertTrue(logs.any { it.startsWith("share: ways=2 chats=1 ms=") })
        assertFalse(logs.any { it.contains("Ana") || it.contains("5550100") || it.contains(app) })
    }

    @Test
    fun SHARE_28_anIdNamesOneChatOfOneApp() {
        assertEquals(ChatId.of(app, "a"), ChatId.of(app, "a"))
        assertNotEquals(ChatId.of(app, "a"), ChatId.of(other, "a"))
        assertNotEquals(ChatId.of("a.b", "cd"), ChatId.of("a.bc", "d"))
    }

    @Test
    fun SHARE_28_aBadPackageIsRefusedNotReadAsEveryApp() {
        start()
        send(mapOf("t" to "share.ways", "seq" to 7, "mime" to "image/png", "pkg" to "not a package"))
        assertEquals("bad_request", readUntil("error")["code"])
        assertTrue(asked.isEmpty())
    }

    @Test
    fun SHARE_28_aPictureTravelsOnItsOwnAndAGoneChatHasNone() {
        start()
        send(mapOf("t" to "chat.icon", "pkg" to app, "id" to ChatId.of(app, phone), "px" to 128))
        assertEquals(mapOf("t" to "chat.icon", "pkg" to app, "id" to ChatId.of(app, phone), "png" to "png-128"),
                     readUntil("chat.icon"))
        send(mapOf("t" to "chat.icon", "pkg" to app, "id" to ChatId.of(app, "gone")))
        assertEquals("", readUntil("chat.icon")["png"])
    }

    /** The platform's read can take a second: touches in open windows never wait for it. */
    @Test
    fun SHARE_28_aSlowListNeverHoldsUpATouch() {
        gate = CountDownLatch(1)
        start()
        open(1, app)
        readUntil("window.opened")
        send(mapOf("t" to "chat.icon", "pkg" to app, "id" to ChatId.of(app, phone)))
        sendFrame(Frames.TYPE_TOUCH, 1, Frames.encodeTouch(TouchPayload(Frames.TOUCH_DOWN, 0, 0.5f, 0.5f)))
        try {
            await { platform.touches.isNotEmpty() }
            assertEquals("the picture is still being read", 1L, gate.count)
        } finally {
            gate.countDown()
        }
        readUntil("chat.icon")
    }

    @Test
    fun SHARE_28_aDropsChatNeedsItsAppAndScreen() {
        val id = ChatId.of(app, phone)
        fun parse(vararg f: Pair<String, Any?>) = DropPolicy.parse(
            mapOf("id" to 1L, "name" to "a.png", "mime" to "image/png", "size" to 4L, "sha256" to "0".repeat(64)) + f).desk
        assertEquals(id, parse("target" to app, "way" to picker, "chat" to id).chat)
        for (bad in listOf(mapOf("chat" to id), mapOf("target" to app, "chat" to id),
                           mapOf("target" to app, "way" to picker, "chat" to phone),
                           mapOf("target" to app, "way" to picker, "chat" to 7))) {
            assertEquals("bad_request", assertThrows(Rejected::class.java) { parse(*bad.toList().toTypedArray()) }.code)
        }
    }

    /** Never another chat, and never the app's own list instead: nothing is sent. */
    @Test
    fun SHARE_28_aDropForAGoneChatIsRefusedBeforeItsBytes() {
        connect(shareWays = ways, shareChats = chats, dropLanding = { _, _, _, _, _, _, _, _ -> })
        listed = emptyList()
        send(mapOf("t" to "drop.start", "id" to 9, "name" to "a.png", "mime" to "image/png", "size" to 4,
                   "sha256" to "0".repeat(64), "target" to app, "way" to picker, "chat" to ChatId.of(app, phone)))
        val result = readUntil("drop.result")
        assertEquals(false, result["ok"])
        assertEquals("chat_gone", result["code"])
    }

    @Test
    fun SHARE_28_theChatReachesTheShareAsItsShortcut() {
        val args = shareCommand("a/.B", listOf("one.png"), listOf("image/png"), app, picker, 11, shortcut = phone)!!
        assertEquals(phone, args[args.indexOf("shortcut") + 1])
        assertFalse("shortcut" in shareCommand("a/.B", listOf("one.png"), listOf("image/png"), app, picker, 11)!!)
    }
}
