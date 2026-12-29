package app.contigua.ui

import android.Manifest
import android.app.Application
import android.os.Binder
import android.os.Looper
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.app.DeckForegroundService
import app.contigua.app.DeckState
import app.contigua.app.NsdState
import app.contigua.app.PairingCheckActivity
import app.contigua.app.Prefs
import app.contigua.proto.Json
import org.junit.After
import app.contigua.app.PageReadingSync
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import rikka.shizuku.Shizuku
import java.time.Duration
import java.util.concurrent.Executor

/**
 * The foreground service's readings reach the status card through the
 * ViewModel (PHONE-4): the notification-access item, like every other fact,
 * must be passed to `mapStatus` rather than kept in the state beside it.
 *
 * The two pairing pushes (Forget All, Forget one Mac) are here too: both run
 * off the main thread, because the push is a binder call and the identity
 * rotation is key generation (docs/specs/pairing.md PAIR-20).
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class DeckViewModelTest {

    private val ctx: Application = ApplicationProvider.getApplicationContext()

    @Before
    fun clean() {
        Prefs.setEnabled(ctx, true)
        Prefs.setAllowConnections(ctx, true)
        Prefs.setAllowPairings(ctx, true)
        DeckState.port = 4711
        DeckState.connected = emptyList()
        DeckState.notifyNoAccess = false
        // The JVM has no Shizuku service; the app's two readings are the
        // process-global binder and the cached grant.
        fakeShizuku(running = true, granted = true)
    }

    @After
    fun tearDown() {
        fakeShizuku(running = false, granted = false)
        DeckState.port = -1
        DeckState.serviceRunning = false
        DeckState.notifyNoAccess = false
        DeckState.advertising = NsdState.Idle
        DeckState.lastPaired = null
        DeckState.pending = null
        Prefs.setEnabled(ctx, false)
    }

    @Test
    fun `a missing listener grant while the Mac asked reaches the card`() {
        // The Mac's switch asked for notifications and the listener grant is
        // missing: the phone's home must show the item, and the service's flag
        // is the only input it comes from.
        DeckState.notifyNoAccess = true

        val vm = DeckViewModel(ctx)

        assertEquals(AttentionKind.NOTIFY_ACCESS, vm.state.value.status.attention)
        assertEquals(StatusState.NEEDS_ATTENTION, vm.state.value.status.state)
    }

    @Test
    fun `no listener flag is no attention item`() {
        DeckState.notifyNoAccess = false

        val vm = DeckViewModel(ctx)

        assertEquals(StatusState.READY, vm.state.value.status.state)
        assertEquals(AttentionKind.NONE, vm.state.value.status.attention)
        assertNull(vm.state.value.connectedMac)
    }

    /** [PAIR-6] The card is the request; the home never complains about the notification it did not get. */
    @Test
    fun `a pairing prompt with notifications denied leaves the home as it was`() {
        shadowOf(ctx).denyPermissions(Manifest.permission.POST_NOTIFICATIONS)
        DeckState.pending = DeckState.PendingPairing("r1", "Studio Mac", "482913")

        val vm = DeckViewModel(ctx)

        assertFalse(vm.state.value.notificationsGranted)
        assertEquals(DeckStatus(StatusState.READY, AttentionKind.NONE), vm.state.value.status)
    }

    /**
     * PAIR-20: the person taps Forget All and the list must empty before the
     * key generation and the binder push even start; both then run on the
     * background executor, the push after the rotation.
     */
    @Test
    fun `forget all empties the list at once and pushes the rotated identity off the main thread`() {
        clearStore()
        Prefs.addPaired(ctx, Prefs.PairedMac("1a2b3c4d", "Studio Mac", "aa".repeat(32)))
        Prefs.addPaired(ctx, Prefs.PairedMac("5e6f7a8b", "Pixel 9", "bb".repeat(32)))
        val before = identityOf(Prefs.serviceStateJson(ctx))
        DeckState.serviceRunning = true
        started()

        val queued = ArrayDeque<Runnable>()
        val pushes = mutableListOf<String>()
        val vm = DeckViewModel(ctx, Executor { queued.addLast(it) }, { pushes.add(it) })
        assertEquals(2, vm.state.value.paired.size)

        vm.forgetAllMacs()

        assertTrue("the list did not empty at once", vm.state.value.paired.isEmpty())
        assertEquals("the store was cleared on the main thread", 2, Prefs.paired(ctx).size)
        assertTrue("the push ran on the main thread", pushes.isEmpty())

        while (queued.isNotEmpty()) queued.removeFirst().run()
        shadowOf(Looper.getMainLooper()).idle()

        assertEquals("one push after the rotation", 1, pushes.size)
        val pushed = Json.parseObject(pushes.single())
        assertEquals("the pushed set is not empty", 0, Json.asList(pushed["clients"])!!.size)
        assertNotEquals("the identity did not rotate", before, identityOf(pushes.single()))
        assertTrue(Prefs.paired(ctx).isEmpty())
        assertTrue(vm.state.value.paired.isEmpty())
        assertTrue("WEB-10: the deck lets the meeting server go", DeckForegroundService.ACTION_GATES in started())
        DeckState.serviceRunning = false
    }

    /** The same rule for one Mac's Undo window: the delayed delete pushes too. */
    @Test
    fun `forgetting one Mac pushes the new list off the main thread`() {
        clearStore()
        Prefs.addPaired(ctx, Prefs.PairedMac("1a2b3c4d", "Studio Mac", "aa".repeat(32)))

        val queued = ArrayDeque<Runnable>()
        val pushes = mutableListOf<String>()
        val vm = DeckViewModel(ctx, Executor { queued.addLast(it) }, { pushes.add(it) })

        DeckState.serviceRunning = true
        started()
        vm.forget(vm.state.value.paired.single())
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofSeconds(5))
        assertTrue("WEB-10: the deck looks again at who needs the meeting server", DeckForegroundService.ACTION_GATES in started())
        DeckState.serviceRunning = false

        assertTrue("the push ran on the main thread", pushes.isEmpty())
        assertTrue("the Mac is still stored after the Undo window", Prefs.paired(ctx).isEmpty())

        while (queued.isNotEmpty()) queued.removeFirst().run()

        assertEquals(1, pushes.size)
        assertEquals(0, Json.asList(Json.parseObject(pushes.single())["clients"])!!.size)
    }

    /** [PAIR-38] a finished pairing says "Paired with <Mac>." once; an old one is never replayed. */
    @Test
    fun `a finished pairing is announced once and an older one is not replayed`() {
        DeckState.lastPaired = DeckState.PairedEvent("old", "Old Mac", 1_000L)
        val vm = DeckViewModel(ctx, Executor { }, { })
        assertNull("an old pairing must not be replayed", vm.snackbar.value)

        DeckState.lastPaired = DeckState.PairedEvent("1a2b3c4d", "Studio Mac", 2_000L)
        vm.refresh()
        assertEquals("Paired with Studio Mac.", vm.snackbar.value)

        vm.consumeSnackbar()
        vm.refresh()
        assertNull("the same pairing is announced once", vm.snackbar.value)
    }

    /** [PHONE-1] [PHONE-26] the advertisement's GaveUp reaches the card. */
    @Test
    fun `an advertisement that gave up reaches the card`() {
        DeckState.advertising = NsdState.GaveUp
        val vm = DeckViewModel(ctx, Executor { }, { })
        assertEquals(AttentionKind.NOT_VISIBLE, vm.state.value.status.attention)

        DeckState.advertising = NsdState.Retrying(2)
        vm.refresh()
        assertEquals("retrying is not yet a failure", AttentionKind.NONE, vm.state.value.status.attention)
    }

    /** [PHONE-8] the prompt's deadline is 120 s after it arrived. */
    @Test
    fun `a pending prompt expires 120 seconds after it arrived`() {
        DeckState.pending = DeckState.PendingPairing("req-1", "Studio Mac", "482913", receivedAtMs = 5_000L)
        val vm = DeckViewModel(ctx, Executor { }, { })
        assertEquals(125_000L, vm.state.value.pending?.expiresAtMs)
    }

    /** [PAIR-42] Allow is not an answer yet: the check opens and the card stays up behind it. */
    @Test
    fun `allow asks the phone's own check and keeps the card`() {
        DeckState.pending = DeckState.PendingPairing("req-1", "Studio Mac", "482913")
        val vm = DeckViewModel(ctx, Executor { }, { })
        started()

        vm.answerPairing(allow = true)

        val opened = shadowOf(ctx).nextStartedActivity
        assertEquals(PairingCheckActivity::class.java.name, opened.component?.className)
        assertEquals("req-1", opened.getStringExtra(DeckForegroundService.EXTRA_REQUEST_ID))
        assertNull(shadowOf(ctx).nextStartedService)
        assertEquals("req-1", DeckState.pending?.requestId)
    }

    private fun identityOf(json: String): String = Json.str(Json.parseObject(json)["identityFp"]).orEmpty()

    /** The store and the identity file, as Clear data would leave them. */
    private fun started(): List<String?> = generateSequence { shadowOf(ctx).nextStartedService }.map { it.action }.toList()

    private fun clearStore() {
        ctx.filesDir.deleteRecursively()
        ctx.filesDir.mkdirs()
        ctx.getSharedPreferences("contigua", android.content.Context.MODE_PRIVATE)
            .edit().clear().commit()
    }

    /** Sets Shizuku's two process-global readings the way its provider would. */
    /** [PHONE-31] "Share open webpage" is off on a fresh install and in the home's state. */
    @Test
    fun `share open webpage is off by default`() {
        clearPageRead()
        assertFalse(Prefs.isAllowPageRead(ctx))
        val vm = DeckViewModel(ctx, Executor { }, { })
        assertFalse(vm.state.value.allowPageRead)
    }

    /** [PHONE-31] a flip stores the pref at once and hands it to the shell off the main thread. */
    @Test
    fun `flipping share open webpage stores it and pushes it to the shell`() {
        clearPageRead()
        val queued = ArrayDeque<Runnable>()
        val pushed = mutableListOf<Boolean>()
        val vm = DeckViewModel(ctx, Executor { queued.addLast(it) }, { }, { pushed += it })

        vm.setAllowPageRead(true)
        assertTrue(Prefs.isAllowPageRead(ctx))
        assertTrue(vm.state.value.allowPageRead)
        assertTrue("the push ran on the main thread", pushed.isEmpty())
        while (queued.isNotEmpty()) queued.removeFirst().run()
        assertEquals(listOf(true), pushed)

        vm.setAllowPageRead(false)
        while (queued.isNotEmpty()) queued.removeFirst().run()
        assertFalse(Prefs.isAllowPageRead(ctx))
        assertFalse(vm.state.value.allowPageRead)
        assertEquals(listOf(true, false), pushed)
    }

    /** [PHONE-31] the Mac's flip (`onPageReadingChanged`) stores the value and moves the home switch. */
    @Test
    fun `the macs flip moves the home switch`() {
        clearPageRead()
        val pushed = mutableListOf<Boolean>()
        val vm = DeckViewModel(ctx, Executor { it.run() }, { }, { pushed += it })
        assertFalse(vm.state.value.allowPageRead)

        PageReadingSync.fromMac(ctx, true)
        assertTrue(Prefs.isAllowPageRead(ctx))
        assertTrue(vm.state.value.allowPageRead)

        PageReadingSync.fromMac(ctx, false)
        assertFalse(Prefs.isAllowPageRead(ctx))
        assertFalse(vm.state.value.allowPageRead)
        // The shell already holds the Mac's value: the app sends nothing back.
        assertTrue(pushed.isEmpty())
    }

    private fun clearPageRead() {
        ctx.getSharedPreferences("contigua", android.content.Context.MODE_PRIVATE).edit()
            .remove(Prefs.KEY_ALLOW_PAGE_READ).commit()
    }

    private fun fakeShizuku(running: Boolean, granted: Boolean) {
        runCatching {
            Shizuku::class.java.getDeclaredField("binder").apply { isAccessible = true }
                .set(null, if (running) Binder() else null)
            Shizuku::class.java.getDeclaredField("permissionGranted").apply { isAccessible = true }
                .setBoolean(null, granted)
        }
    }
}
