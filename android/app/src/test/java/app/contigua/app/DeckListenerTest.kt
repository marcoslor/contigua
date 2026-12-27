package app.contigua.app

import android.app.Application
import android.content.Intent
import android.os.Looper
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.IDeckService
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ServiceController
import org.robolectric.annotation.Config
import java.lang.reflect.Proxy
import java.time.Duration

/** [PAIR-39] The deck service runs the listener machine: its events come from the real callbacks. */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class DeckListenerTest {

    private val ctx: Application = ApplicationProvider.getApplicationContext()
    private val calls = mutableListOf<String>()
    private lateinit var controller: ServiceController<DeckForegroundService>

    @Before
    fun clean() = reset()

    @After
    fun tearDown() {
        runCatching { controller.destroy() }
        reset()
    }

    private fun reset() {
        Prefs.setEnabled(ctx, false)
        Prefs.setAllowConnections(ctx, true)
        DeckState.port = -1
        DeckState.shellFailure = null
        DeckState.shizukuRunning = false
        DeckState.shizukuGranted = false
    }

    private fun create(): DeckForegroundService {
        controller = Robolectric.buildService(DeckForegroundService::class.java).create()
        return controller.get()
    }

    /** The shell service as a recorder: every call it gets, by name. */
    private fun shell(): IDeckService = Proxy.newProxyInstance(
        javaClass.classLoader, arrayOf(IDeckService::class.java),
    ) { _, method, _ ->
        calls.add(method.name)
        if (method.name == "startServer") 4711 else null
    } as IDeckService

    private fun DeckForegroundService.gate(on: Boolean) {
        Prefs.setAllowConnections(ctx, on)
        onStartCommand(Intent(ctx, DeckForegroundService::class.java).setAction(DeckForegroundService.ACTION_GATES), 0, 0)
    }

    @Test
    fun `PAIR-39 without Shizuku the app listens, and hands over when the shell service comes`() {
        val service = create()
        assertEquals("app", service.listenerToken())
        assertEquals("the app's own port is not a serving phone", -1, DeckState.port)

        service.onServiceReady(shell())
        assertEquals("shell", service.listenerToken())
        assertEquals(4711, DeckState.port)
        assertEquals(
            "the gates are known before it listens",
            listOf("setPairedClients", "setGates", "startServer"),
            calls.filter { it in setOf("setPairedClients", "setGates", "startServer") },
        )
    }

    @Test
    fun `PAIR-39 with connections off nothing of the app's listens`() {
        Prefs.setAllowConnections(ctx, false)
        val service = create()
        assertEquals("off", service.listenerToken())
        service.gate(true)
        assertEquals("app", service.listenerToken())
        service.gate(false)
        assertEquals("off", service.listenerToken())
        service.onServiceReady(shell())
        assertEquals("the shell service refuses by name", "off_shell", service.listenerToken())
        service.gate(true)
        assertEquals("shell", service.listenerToken())
    }

    @Test
    fun `PAIR-39 an installed Shizuku gets a moment before the app takes over`() {
        shadowOf(ctx.packageManager).installPackage(
            android.content.pm.PackageInfo().apply {
                packageName = DeckForegroundService.SHIZUKU_PACKAGE
                applicationInfo = android.content.pm.ApplicationInfo().apply { packageName = DeckForegroundService.SHIZUKU_PACKAGE }
            },
        )
        val service = create()
        assertEquals("holding", service.listenerToken())
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(ListenerMachine.HOLD_MS))
        assertEquals("app", service.listenerToken())
    }

    @Test
    fun `PAIR-39 a stopped deck listens to nobody`() {
        val service = create()
        service.onTaskRemoved(null)
        assertEquals("off", service.listenerToken())
    }
}
