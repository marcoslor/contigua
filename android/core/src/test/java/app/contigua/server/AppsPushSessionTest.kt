package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger

/**
 * [DECK-35] The `apps` push on a real session: a package change sends one fresh
 * unsolicited `apps`, a burst is one push, an unchanged list sends nothing, the
 * watch lives from `welcome` to the session's end, a refused watch breaks
 * nothing, and the log carries counts only.
 */
class AppsPushSessionTest : SessionFixture() {

    private class FakePackageEvents : PackageEvents {
        val started = AtomicInteger()
        val stopped = AtomicInteger()
        @Volatile var accept = true
        @Volatile var handler: (() -> Unit)? = null

        override fun start(onChange: () -> Unit): Boolean {
            started.incrementAndGet()
            if (!accept) return false
            handler = onChange
            return true
        }

        override fun stop() {
            stopped.incrementAndGet()
            handler = null
        }

        fun emit() {
            handler?.invoke()
        }
    }

    private val calc = AppEntry("com.example.calc", "Calc", "com.example.calc/.Main", multi = false)
    private val notes = AppEntry("com.example.notes", "Notes", "com.example.notes/.Main", multi = true)

    private val logs = CopyOnWriteArrayList<String>()
    private val events = FakePackageEvents()

    /** Short real-time windows: 100 ms of quiet, 400 ms cap. */
    private fun connectWatching() {
        connect(
            packageEvents = events,
            appsPushTiming = AppsPush.Timing(quietMs = 100, maxWaitMs = 400),
            log = { logs.add(it) },
        )
        platform.apps = listOf(calc)
        send(mapOf("t" to "apps.list"))
        assertEquals(listOf("com.example.calc"), pkgs(readUntil("apps")))
    }

    private fun pkgs(apps: Map<String, Any?>): List<String?> =
        (apps["apps"] as List<*>).map { (it as Map<*, *>)["pkg"] as String? }

    private fun appsWithin(ms: Long) = jsonWithin(ms).filter { it["t"] == "apps" }

    @Test
    fun theWatchStartsAtWelcome_DECK35() {
        connectWatching()
        assertEquals(1, events.started.get())
        assertEquals(0, events.stopped.get())
    }

    @Test
    fun aPackageChangePushesOneFreshAppsWithNoRequest_DECK35() {
        connectWatching()
        platform.apps = listOf(calc, notes)
        events.emit()

        val pushed = appsWithin(1_500)
        assertEquals(1, pushed.size)
        assertEquals(listOf("com.example.calc", "com.example.notes"), pkgs(pushed.single()))
        val entry = (pushed.single()["apps"] as List<*>)[1] as Map<*, *>
        assertEquals("Notes", entry["label"])
        assertEquals("com.example.notes/.Main", entry["activity"])
        assertEquals(true, entry["multi"])
    }

    @Test
    fun aRemovedAppIsPushedToo_DECK35() {
        connectWatching()
        platform.apps = emptyList()
        events.emit()

        val pushed = appsWithin(1_500)
        assertEquals(1, pushed.size)
        assertEquals(emptyList<String>(), pkgs(pushed.single()))
    }

    @Test
    fun aBurstOfChangesIsOnePush_DECK35() {
        connectWatching()
        platform.apps = listOf(calc, notes)
        repeat(5) { events.emit() }

        assertEquals(1, appsWithin(1_500).size)
        assertTrue(logs.any { it == "apps push: sent apps=2 changes=5" })
    }

    @Test
    fun anUnchangedListSendsNothing_DECK35() {
        connectWatching()
        events.emit()

        assertEquals(emptyList<Map<String, Any?>>(), appsWithin(1_000))
        assertTrue(logs.any { it == "apps push: unchanged apps=1 changes=1" })
    }

    @Test
    fun theSessionsEndStopsTheWatchAndPushesNothingAfter_DECK35() {
        connectWatching()
        platform.apps = listOf(calc, notes)
        closeClient()
        await { events.stopped.get() == 1 }

        // The platform may still deliver one late callback; it pushes nothing.
        events.emit()
        Thread.sleep(300) // real-time: past the 100 ms quiet window a live watch would wait
        assertFalse(logs.any { it.startsWith("apps push: sent") || it.startsWith("apps push: unchanged") })
        assertTrue(logs.any { it == "apps push: stopped" })
    }

    @Test
    fun aRefusedWatchBreaksNothing_DECK35() {
        events.accept = false
        connectWatching()

        assertEquals(1, events.started.get())
        assertTrue(logs.any { it == "apps push: refused (no push)" })
        // The session still answers the Mac's own request.
        platform.apps = listOf(calc, notes)
        send(mapOf("t" to "apps.list"))
        assertEquals(listOf("com.example.calc", "com.example.notes"), pkgs(readUntil("apps")))
    }

    @Test
    fun theLogCarriesCountsAndNoPackageOrLabel_DECK35() {
        connectWatching()
        platform.apps = listOf(calc, notes)
        events.emit()
        assertEquals(1, appsWithin(1_500).size)

        val push = logs.filter { it.startsWith("apps push") }
        assertTrue(push.contains("apps push: watching"))
        assertTrue(push.contains("apps push: sent apps=2 changes=1"))
        for (line in logs) {
            assertFalse(line, line.contains("com.example"))
            assertFalse(line, line.contains("Notes") || line.contains("Calc"))
        }
    }
}
