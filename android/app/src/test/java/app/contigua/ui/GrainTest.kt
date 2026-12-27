package app.contigua.ui

import app.contigua.ui.theme.GRAIN_SIDE
import app.contigua.ui.theme.grainPixels
import kotlin.math.abs
import org.junit.Assert.assertTrue
import org.junit.Test

/** [PHONE-15] the grain is noise: the eye finds no pattern to follow. */
class GrainTest {

    @Test
    fun `PHONE-15 no part of the grain lines up with another`() {
        val specks = grainPixels().map { pixel ->
            val alpha = (pixel ushr 24).toDouble()
            if (pixel and 0xFFFFFF == 0) -alpha else alpha
        }.toDoubleArray()
        // A strip of it against itself moved right, moved down and moved both ways.
        val strip = 0 until GRAIN_SIDE * 40
        val power = strip.sumOf { specks[it] * specks[it] }
        val moves = (1..GRAIN_SIDE / 2).flatMap { listOf(it, it * GRAIN_SIDE, it * GRAIN_SIDE + it) }
        for (move in moves) {
            val alike = strip.sumOf { specks[it] * specks[(it + move) % specks.size] } / power
            assertTrue("moved by $move it is $alike the same", abs(alike) < 0.03)
        }
    }

    @Test
    fun `PHONE-15 one tile is about as wide as a phone`() {
        assertTrue(GRAIN_SIDE > 1000)
    }
}
