package app.contigua.server

import app.contigua.proto.Frames

/**
 * The events a real mouse's primary button makes (WIN-15), for one MOUSE
 * frame: a press is ACTION_DOWN then ACTION_BUTTON_PRESS, a release is
 * ACTION_BUTTON_RELEASE then ACTION_UP, both with the button as the action
 * button. Text views and web contents select on a held mouse button where a
 * finger would scroll; a list still scrolls under a mouse drag.
 */
object MousePress {
    /** `MotionEvent` action and button values; core has no Android classes. */
    const val ACTION_DOWN = 0
    const val ACTION_UP = 1
    const val ACTION_MOVE = 2
    const val ACTION_CANCEL = 3
    const val ACTION_BUTTON_PRESS = 11
    const val ACTION_BUTTON_RELEASE = 12
    const val BUTTON_PRIMARY = 1

    /**
     * One injected event: its `MotionEvent` action, the buttons held after it
     * and the button it is about (0 for a down, move, up or cancel).
     */
    data class Step(val action: Int, val buttonState: Int, val actionButton: Int)

    /** An unknown action makes nothing. */
    fun steps(action: Int): List<Step> = when (action) {
        Frames.TOUCH_DOWN -> listOf(
            Step(ACTION_DOWN, BUTTON_PRIMARY, 0),
            Step(ACTION_BUTTON_PRESS, BUTTON_PRIMARY, BUTTON_PRIMARY),
        )
        Frames.TOUCH_MOVE -> listOf(Step(ACTION_MOVE, BUTTON_PRIMARY, 0))
        Frames.TOUCH_UP -> listOf(
            Step(ACTION_BUTTON_RELEASE, 0, BUTTON_PRIMARY),
            Step(ACTION_UP, 0, 0),
        )
        Frames.TOUCH_CANCEL -> listOf(Step(ACTION_CANCEL, 0, 0))
        else -> emptyList()
    }
}
