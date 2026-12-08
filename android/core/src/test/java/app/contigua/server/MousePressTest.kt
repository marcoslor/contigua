package app.contigua.server

import app.contigua.proto.Frames
import app.contigua.server.MousePress.Step
import org.junit.Assert.assertEquals
import org.junit.Test

/** WIN-15: the events one MOUSE frame becomes, as a real mouse's primary button makes them. */
class MousePressTest {

    @Test
    fun aPressIsADownThenTheButtonPress() { // [WIN-15]
        assertEquals(
            listOf(
                Step(MousePress.ACTION_DOWN, MousePress.BUTTON_PRIMARY, 0),
                Step(MousePress.ACTION_BUTTON_PRESS, MousePress.BUTTON_PRIMARY, MousePress.BUTTON_PRIMARY),
            ),
            MousePress.steps(Frames.TOUCH_DOWN),
        )
    }

    @Test
    fun aMoveHoldsTheButton() { // [WIN-15]
        assertEquals(listOf(Step(MousePress.ACTION_MOVE, MousePress.BUTTON_PRIMARY, 0)), MousePress.steps(Frames.TOUCH_MOVE))
    }

    @Test
    fun aReleaseIsTheButtonReleaseThenTheUp() { // [WIN-15]
        assertEquals(
            listOf(
                Step(MousePress.ACTION_BUTTON_RELEASE, 0, MousePress.BUTTON_PRIMARY),
                Step(MousePress.ACTION_UP, 0, 0),
            ),
            MousePress.steps(Frames.TOUCH_UP),
        )
    }

    @Test
    fun aCancelLetsGoOfEverything() { // [WIN-15]
        assertEquals(listOf(Step(MousePress.ACTION_CANCEL, 0, 0)), MousePress.steps(Frames.TOUCH_CANCEL))
    }

    @Test
    fun anUnknownActionMakesNothing() { // [WIN-15]
        assertEquals(emptyList<Step>(), MousePress.steps(9))
    }
}
