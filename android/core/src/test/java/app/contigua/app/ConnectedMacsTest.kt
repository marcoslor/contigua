package app.contigua.app

import org.junit.Assert.assertEquals
import org.junit.Test

/** The app's list of connected Macs, from one Mac's change at a time ([PHONE-9], [PAIR-46]). */
class ConnectedMacsTest {

    private val studio = ConnectedMac("c1", "Studio", 1)
    private val book = ConnectedMac("c2", "MacBook", 0)

    @Test
    fun `PHONE-9 a Mac that connects goes to the end and keeps its place`() {
        assertEquals(listOf(studio), ConnectedMacs.changed(emptyList(), true, "c1", "Studio", 1))
        assertEquals(listOf(studio, book), ConnectedMacs.changed(listOf(studio), true, "c2", "MacBook", 0))
        assertEquals(listOf(studio.copy(windows = 3), book),
            ConnectedMacs.changed(listOf(studio, book), true, "c1", "Studio", 3))
    }

    @Test
    fun `PHONE-9 a Mac that leaves takes only its own row`() {
        assertEquals(listOf(book), ConnectedMacs.changed(listOf(studio, book), false, "c1", null, 0))
        assertEquals(listOf(studio), ConnectedMacs.changed(listOf(studio), false, "c9", null, 0))
        assertEquals("a session that never said who it was", listOf(studio),
            ConnectedMacs.changed(listOf(studio), false, null, null, 0))
    }

    @Test
    fun `PAIR-46 the later of two equal names is numbered`() {
        assertEquals(
            mapOf("a" to "MacBook", "b" to "MacBook 2", "c" to "Studio", "d" to "MacBook 3"),
            distinctNames(listOf("a" to "MacBook", "b" to "MacBook", "c" to "Studio", "d" to "MacBook")),
        )
        assertEquals("a name already taken is not given twice",
            mapOf("a" to "Mac", "b" to "Mac 2", "c" to "Mac 3"),
            distinctNames(listOf("a" to "Mac", "b" to "Mac 2", "c" to "Mac")))
    }
}
