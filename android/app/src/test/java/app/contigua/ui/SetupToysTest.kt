package app.contigua.ui

import androidx.compose.ui.geometry.Offset
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** [PHONE-35]: the opening's stickers and its mark, as a finger finds them. */
class SetupToysTest {

    private val plan = OpeningPlan(FILM_WIDTH, FILM_LEAST_HEIGHT)
    private val toys = Toys(plan)
    private val felt = mutableListOf<Toys.Felt>()

    private fun Toys.run(seconds: Float) = repeat((seconds * 60).toInt()) { step(1 / 60f)?.let { felt += it } }

    private fun Toys.sticker(carries: Carries) = stickers.first { it.carries == carries }

    private fun home(carries: Carries) = Offset(carries.x, carries.y)

    private fun settled() = toys.apply {
        burst()
        run(3f)
    }

    /** Six pixels of floating, and what a neighbour's nudge leaves. */
    private fun assertHome(toys: Toys) = Carries.entries.forEach {
        assertTrue("$it", (toys.sticker(it).at - home(it)).getDistance() < 14)
    }

    @Test
    fun `the stickers burst out of the O and find their places`() {
        assertFalse(toys.down(home(Carries.APPS)))
        assertNull(toys.step(1f))
        toys.burst()
        assertEquals(1, toys.rings.size)
        assertTrue(toys.stickers.all { it.at == plan.o })
        toys.run(3f)
        assertHome(toys)
        assertTrue(toys.rings.isEmpty())
        // Nothing is felt that no finger did.
        assertEquals(emptyList<Toys.Felt>(), felt)
    }

    @Test
    fun `a sticker follows the finger, says its name and goes home`() {
        settled()
        assertTrue(toys.down(home(Carries.FILES)))
        assertEquals(Carries.FILES, toys.stickers.last().carries)
        toys.move(Offset(200f, 600f))
        toys.run(0.5f)
        assertTrue((toys.sticker(Carries.FILES).at - Offset(200f, 600f)).getDistance() < 14)
        assertTrue(toys.sticker(Carries.FILES).named > 0)
        toys.up()
        toys.run(6f)
        assertEquals(0f, toys.sticker(Carries.FILES).named)
        assertHome(toys)
    }

    @Test
    fun `a throw stays on the screen, bumps and is felt`() {
        settled()
        toys.down(home(Carries.CLIPBOARD))
        for (x in 1..5) {
            toys.move(home(Carries.CLIPBOARD) + Offset(x * 45f, 0f))
            toys.run(1 / 60f)
        }
        toys.up()
        repeat(240) {
            toys.run(1 / 60f)
            for (sticker in toys.stickers) {
                val r = sticker.carries.radius - 1
                assertTrue("${sticker.carries}", sticker.at.x in r..FILM_WIDTH - r && sticker.at.y in r..FILM_LEAST_HEIGHT - r)
            }
        }
        assertTrue(Toys.Felt.KNOCK in felt)
    }

    @Test
    fun `the O comes out of the C and clicks back in`() {
        settled()
        assertTrue(toys.down(plan.o))
        toys.move(plan.o + Offset(20f, -160f))
        toys.run(0.4f)
        assertEquals(listOf(Toys.Felt.FREED), felt.filter { it != Toys.Felt.KNOCK })
        assertTrue((toys.o - Offset(20f, -160f)).getDistance() < 2)
        toys.up()
        toys.run(0.4f)
        assertEquals(listOf(Toys.Felt.FREED, Toys.Felt.CLICK), felt.filter { it != Toys.Felt.KNOCK })
        toys.run(6f)
        assertEquals(0f, toys.o.getDistance(), 0.5f)
        assertHome(toys)
    }

    @Test
    fun `an O barely moved just goes back`() {
        settled()
        toys.down(plan.o)
        toys.move(plan.o + Offset(20f, 0f))
        toys.run(0.3f)
        toys.up()
        toys.run(1f)
        assertTrue(felt.none { it != Toys.Felt.KNOCK })
        assertEquals(0f, toys.o.getDistance(), 0.5f)
    }

    @Test
    fun `the C gives and springs back`() {
        settled()
        assertTrue(toys.down(plan.mark + Offset(20f, 100f)))
        toys.move(plan.mark + Offset(120f, 100f))
        toys.run(0.8f)
        assertEquals(30f, toys.mark.x, 3f)
        toys.up()
        toys.run(2f)
        assertEquals(0f, toys.mark.getDistance(), 0.5f)
    }

    /** With the phone's animations off a finger still moves things, and then all of it is still. */
    @Test
    fun `calm toys come to rest`() {
        val calm = Toys(plan, calm = true).apply { settle() }
        assertFalse(calm.busy)
        assertTrue(calm.down(home(Carries.MUSIC)))
        assertTrue(calm.busy)
        calm.move(Offset(300f, 600f))
        calm.run(0.4f)
        calm.up()
        calm.run(3f)
        assertFalse(calm.busy)
        assertEquals(0f, (calm.sticker(Carries.MUSIC).at - home(Carries.MUSIC)).getDistance(), 1f)
    }

    /** A wide or tall screen keeps the column in its middle, and the edges are the screen's. */
    @Test
    fun `the places follow the screen`() {
        val wide = OpeningPlan(800f, 1000f)
        assertEquals(205f, wide.left, 0.01f)
        val there = Toys(wide).apply { settle() }
        assertTrue(there.down(home(Carries.APPS) + Offset(wide.left, wide.top)))
    }

    @Test
    fun `the film joins once`() {
        assertTrue(OpeningFilm.joins(OpeningFilm.JOIN - 0.001f, OpeningFilm.JOIN + 0.01f))
        assertFalse(OpeningFilm.joins(OpeningFilm.JOIN, OpeningFilm.DONE))
        assertFalse(OpeningFilm.joins(0f, 0.5f))
        assertTrue(OpeningFilm.groundIsLight(0f))
        assertFalse(OpeningFilm.groundIsLight(OpeningFilm.MARK + 0.1f))
    }
}
