package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * NOTIFY-2's one grant attempt: the command, the poll of the listener list,
 * and a log line that carries the outcome only, never the component (R-PRIV-1,
 * #419).
 */
class ListenerGrantTest {

    private val component = "com.test.loggrant/com.test.loggrant.Listener"
    private val logs = ArrayList<String>()
    private val calls = ArrayList<List<String>>()

    @Test
    fun aGrantThatLandsLogsTheOutcomeAndNeverTheComponent() {
        var reads = 0
        val granted = ListenerGrant.attempt(
            component,
            held = false,
            run = { argv ->
                calls.add(argv.toList())
                if (argv[0] == "settings" && ++reads >= 2) component else ""
            },
            log = { logs.add(it) },
            pause = {},
        )

        assertTrue(granted)
        assertEquals(listOf("cmd", "notification", "allow_listener", component), calls.first())
        assertEquals(2, reads)
        assertFalse("log carried the component", logs.joinToString("\n").contains("com.test.loggrant"))
        assertEquals(listOf("notify: listener grant=true"), logs)
    }

    @Test
    fun aGrantThatNeverLandsLogsFalseAndNeverTheComponent() {
        var pauses = 0
        val granted = ListenerGrant.attempt(
            component,
            held = false,
            run = { "" },
            log = { logs.add(it) },
            pause = { pauses++ },
        )

        assertFalse(granted)
        assertEquals(15, pauses)
        assertFalse("log carried the component", logs.joinToString("\n").contains("com.test.loggrant"))
        assertEquals(listOf("notify: listener grant=false"), logs)
    }

    /** [NOTIFY-2] access the person took away is asked for, not taken back. */
    @Test
    fun accessThatWasHeldIsNeverTakenBack() {
        val granted = ListenerGrant.attempt(component, held = true, run = { calls.add(it.toList()); component }, log = { logs.add(it) })

        assertFalse(granted)
        assertTrue(calls.isEmpty())
        assertEquals(listOf("notify: listener grant=asks"), logs)
    }
}
