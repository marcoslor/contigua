package app.contigua.server

import android.os.Binder
import android.os.IBinder
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.IDeckCallback
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** PHONE-36 (#503): a shell service its app never comes back to ends itself. */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class DeckServiceAbsenceTest {

    /** The app's process, as its binder's death tells of it. */
    private class App : IDeckCallback.Default() {
        private var death: IBinder.DeathRecipient? = null
        private val binder = object : Binder() {
            override fun linkToDeath(recipient: IBinder.DeathRecipient, flags: Int) {
                death = recipient
            }
        }
        override fun asBinder(): IBinder = binder
        fun die() = checkNotNull(death).binderDied()
    }

    private val exits = mutableListOf<Int>()
    private val waits = mutableListOf<() -> Unit>()

    private fun service(allowedCallerUid: Int? = null) = DeckService(
        null, processUid = { 2000 }, allowedCallerUid = allowedCallerUid,
        exit = { exits += it },
        later = { ms, block ->
            assertEquals(AppAbsence.WAIT_MS, ms)
            waits += block
        },
    )

    @Test
    fun `PHONE-36 the service ends when no app comes back in time`() {
        val service = service()
        val app = App()
        service.setCallback(app)
        app.die()
        assertEquals("it ended before the wait", emptyList<Int>(), exits)
        waits.single().invoke()
        assertEquals(listOf(0), exits)
    }

    @Test
    fun `PHONE-36 an app that comes back keeps the service`() {
        val service = service()
        val app = App()
        service.setCallback(app)
        app.die()
        service.setCallback(App())
        waits.single().invoke()
        assertEquals(emptyList<Int>(), exits)
    }

    @Test
    fun `PHONE-36 the root shim's child leaves its end to the shim`() {
        val service = service(allowedCallerUid = 10_001)
        val app = App()
        service.setCallback(app)
        app.die()
        assertEquals(0, waits.size)
    }
}
