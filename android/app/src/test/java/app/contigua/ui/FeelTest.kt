package app.contigua.ui

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.dp
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.ui.theme.Feel
import app.contigua.ui.theme.Hand
import app.contigua.ui.theme.LocalHand
import app.contigua.ui.theme.Manner
import app.contigua.ui.theme.Turns
import app.contigua.ui.theme.clicks
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.annotation.Config

/** [PHONE-34]: what a finger feels, and whose turn on the motor it is. */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class FeelTest {

    @get:Rule
    val compose = createComposeRule()

    private val turns = Turns()
    private val felt = mutableListOf<Feel>()

    @Test
    fun `a finger is felt at once, and its lifting after the click is whole`() {
        assertEquals(0L, turns.wait(Feel.JOINS, 1_000))
        assertEquals(0L, turns.wait(Feel.PRESS, 1_010))
        assertEquals(Feel.PRESS.holds - 5, turns.wait(Feel.RELEASE, 1_015))
        assertEquals(0L, turns.wait(Feel.RELEASE, 2_000))
    }

    @Test
    fun `ribs and bumps give way to a click`() {
        assertEquals(0L, turns.wait(Feel.SNAP, 1_000))
        assertNull(turns.wait(Feel.RIB, 1_050))
        assertNull(turns.wait(Feel.BUMP, 1_000 + Feel.SNAP.holds - 1))
        assertEquals(0L, turns.wait(Feel.RIB, 1_000 + Feel.SNAP.holds))
    }

    @Test
    fun `what would come too late does not come`() {
        turns.wait(Feel.JOINS, 1_000)
        assertNull(turns.wait(Feel.RELEASE, 1_010))
    }

    /** The motor takes ten beats at a time and strengths from 0 to 1; what is held is what is heard. */
    @Test
    fun `every feel is one the motor can play`() {
        for (feel in Feel.entries) {
            assertTrue("$feel", feel.beats.size in 1..10)
            assertTrue("$feel", feel.beats.all { it.strength in 0f..1f && it.wait in 0..1_000 })
            if (feel.manner == Manner.GIVES_WAY) assertTrue("$feel", feel.holds > 0)
        }
    }

    @Test
    fun `a button clicks in and out, and only in when the finger slides off`() {
        compose.setContent {
            CompositionLocalProvider(LocalHand provides Hand { feel, _ -> felt += feel }) {
                Box(Modifier.size(80.dp).testTag("button").clicks())
            }
        }
        compose.onNodeWithTag("button").performTouchInput { down(center) }
        assertEquals(listOf(Feel.PRESS), felt)
        compose.onNodeWithTag("button").performTouchInput { up() }
        assertEquals(listOf(Feel.PRESS, Feel.RELEASE), felt)
        compose.onNodeWithTag("button").performTouchInput {
            down(center)
            moveBy(androidx.compose.ui.geometry.Offset(0f, height * 3f))
            up()
        }
        assertEquals(listOf(Feel.PRESS, Feel.RELEASE, Feel.PRESS), felt)
    }
}
