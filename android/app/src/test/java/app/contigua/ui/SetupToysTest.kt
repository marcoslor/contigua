package app.contigua.ui

import androidx.compose.ui.geometry.Offset
import app.contigua.ui.theme.Feel
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** [PHONE-35]: the opening's stickers and its mark, as a finger finds them. */
class SetupToysTest {

    private val plan = OpeningPlan(FILM_WIDTH, FILM_LEAST_HEIGHT)
    private val toys = Toys(plan)
    private val felt = mutableListOf<Toys.Felt>()

    private fun Toys.run(seconds: Float) = repeat((seconds * 60).toInt()) { felt += step(1 / 60f) }

    private fun Toys.sticker(carries: Carries) = stickers.first { it.carries == carries }

    private fun home(carries: Carries) = Offset(carries.x, carries.y)

    private fun clicks() = felt.map { it.feel }.filter { it == Feel.FREED || it == Feel.SNAP }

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
        assertEquals(emptyList<Toys.Felt>(), toys.step(1f))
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
    fun `a sticker follows the finger, runs over ribs and goes home`() {
        settled()
        assertTrue(toys.down(home(Carries.FILES)))
        assertEquals(Carries.FILES, toys.stickers.last().carries)
        toys.move(Offset(200f, 600f))
        toys.run(0.5f)
        assertTrue((toys.sticker(Carries.FILES).at - Offset(200f, 600f)).getDistance() < 14)
        assertTrue(felt.count { it.feel == Feel.RIB } > 3)
        toys.up()
        toys.run(6f)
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
        val bumps = felt.filter { it.feel == Feel.BUMP }
        assertTrue(bumps.size > 1)
        assertTrue(bumps.maxOf { it.strength } > 1.5f * bumps.minOf { it.strength })
        assertTrue(bumps.all { it.strength in 0f..1f })
    }

    /** The hotspot's sticker once sat for good between the O and the edge, its place straight below. */
    @Test
    fun `wherever a sticker is let go, it gets home`() {
        val lost = mutableListOf<String>()
        for (carries in Carries.entries) for (x in 40..350 step 62) for (y in 40..800 step 76) {
            val toys = Toys(plan).apply {
                burst()
                run(2f)
            }
            assertTrue(toys.down(toys.sticker(carries).at))
            toys.move(Offset(x.toFloat(), y.toFloat()))
            toys.run(0.4f)
            toys.up()
            toys.run(7f)
            for (it in Carries.entries) {
                val far = (toys.sticker(it).at - home(it)).getDistance()
                if (far > 25) lost += "$it by ${far.toInt()} after $carries from $x, $y"
            }
        }
        assertEquals(emptyList<String>(), lost)
    }

    @Test
    fun `the O comes out of the C and clicks back in`() {
        settled()
        assertTrue(toys.down(plan.o))
        for (y in 1..32) {
            toys.move(plan.o + Offset(20f, y * -5f))
            toys.run(1 / 60f + 0.001f)
        }
        toys.run(0.2f)
        assertEquals(listOf(Feel.FREED), clicks())
        // It strains harder and harder until it comes.
        val strain = felt.takeWhile { it.feel != Feel.FREED }.filter { it.feel == Feel.RIB }.map { it.strength }
        assertTrue(strain.size > 2 && strain == strain.sorted())
        assertTrue((toys.o - Offset(20f, -160f)).getDistance() < 2)
        toys.up()
        toys.run(0.4f)
        assertEquals(listOf(Feel.FREED, Feel.SNAP), clicks())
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
        assertEquals(emptyList<Feel>(), clicks())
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
        felt.clear()
        toys.run(2f)
        val swings = felt.filter { it.feel == Feel.WOBBLE }.map { it.strength }
        assertTrue(swings.size > 1 && swings == swings.sortedDescending())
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

    /** [PHONE-34] each thing in a film is felt once, however the frames fall, and the pictures' only the first time round. */
    @Test
    fun `the films are felt as they play`() {
        for (frame in listOf(1 / 120f, 1 / 24f)) {
            val opening = mutableListOf<Feel>()
            var t = 0f
            while (t < OpeningFilm.DONE) {
                opening += OpeningFilm.SCORE.between(t, t + frame)
                t += frame
            }
            assertEquals(OpeningFilm.SCORE.map { it.second }, opening)
            val mac = mutableListOf<Feel>()
            var go = 0f
            while (go < MacFilm.SETTLED) {
                mac += MacFilm.SCORE.between(go, go + frame)
                go += frame
            }
            assertEquals(MacFilm.SCORE.map { it.second }, mac)
            val pictures = mutableListOf<Feel>()
            var at = 0f
            repeat((60 / frame).toInt()) {
                pictures += AddFilm.SCORE.between(at, at + frame)
                at = AddFilm.wrap(at + frame)
            }
            assertEquals(AddFilm.SCORE.map { it.second }, pictures)
        }
    }

    /** [PHONE-37] one computer moves at a time, and neither jumps where the turn passes. */
    @Test
    fun `the two pictures take turns`() {
        val step = 0.01f
        repeat((3 * AddFilm.LOOP / step).toInt()) {
            val t = it * step
            val mac = AddFilm.mac(t + step) != AddFilm.mac(t)
            val browser = AddFilm.browser(t + step) != AddFilm.browser(t)
            // Within one frame the turn may pass.
            val passes = AddFilm.browser(t) == 0f || AddFilm.browser(t + step) == 0f
            assertFalse("both move at $t", mac && browser && !passes)
            assertTrue(AddFilm.mac(t) in 0f..MacFilm.LOOP + step && AddFilm.browser(t) in 0f..AddFilm.BROWSER)
        }
        // Waiting, the Mac shows what it found; its own turn ends where it began.
        assertTrue(AddFilm.mac(8f) > MacFilm.FOUND + 1.4f)
        assertEquals(MacFilm.LOOP, AddFilm.mac(AddFilm.LOOP - 0.001f), 0.01f)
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
