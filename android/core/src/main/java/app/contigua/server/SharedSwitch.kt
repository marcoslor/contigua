package app.contigua.server

/**
 * One switch that the phone owns and both sides show, for what a Mac may use
 * from this phone (notification sharing: NOTIFY-1, PHONE-36). The app stores
 * the person's choice; the shell service holds this copy and enforces it. A
 * further shared switch is one more [SharedSwitch] with its own messages.
 */
enum class SharedChoice {
    /** The app has not pushed its stored choice yet: off, and no Mac may fill it in. */
    UNKNOWN,

    /** Nobody chose on this phone yet: off, and the only state an `ifUnset` value may fill. */
    UNSET,
    OFF,
    ON,
    ;

    val isOn: Boolean get() = this == ON

    companion object {
        fun of(on: Boolean): SharedChoice = if (on) ON else OFF

        /** The app's stored value; null means it holds none. */
        fun stored(on: Boolean?): SharedChoice = if (on == null) UNSET else of(on)
    }
}

sealed interface SharedSwitchEvent {
    /** A session reached `welcome`: the Mac hears the phone's value. */
    data object Welcome : SharedSwitchEvent

    /** The app's stored choice, pushed at every bind and every flip; null when it holds none. */
    data class PhoneSaid(val on: Boolean?) : SharedSwitchEvent

    /**
     * The Mac sent a value. With [ifUnset] it is the choice a person made on
     * that Mac before the phone owned the switch, and it counts only while
     * nobody has chosen on the phone; without it, it is a person's flip.
     */
    data class MacSaid(val on: Boolean, val ifUnset: Boolean = false) : SharedSwitchEvent
}

sealed interface SharedSwitchAction {
    /** Tell the live Mac, if there is one. */
    data class SendState(val choice: SharedChoice) : SharedSwitchAction

    /** Tell the app, which stores the value (with [ifUnset]: only when it holds none). */
    data class NotifyApp(val on: Boolean, val ifUnset: Boolean) : SharedSwitchAction
}

data class SharedSwitchStep(val state: SharedChoice, val actions: List<SharedSwitchAction>)

object SharedSwitches {

    /**
     * The one transition. The app's value always replaces this copy; the Mac
     * hears it only when it changed. A Mac's flip changes the value and tells
     * the app when it changed; an `ifUnset` value does so only from
     * [SharedChoice.UNSET]. The Mac is always answered, so its switch settles
     * on the phone's word.
     */
    fun transition(state: SharedChoice, event: SharedSwitchEvent): SharedSwitchStep = when (event) {
        SharedSwitchEvent.Welcome -> SharedSwitchStep(state, listOf(SharedSwitchAction.SendState(state)))
        is SharedSwitchEvent.PhoneSaid -> {
            val next = SharedChoice.stored(event.on)
            SharedSwitchStep(next, if (next == state) emptyList() else listOf(SharedSwitchAction.SendState(next)))
        }
        is SharedSwitchEvent.MacSaid -> {
            val next = if (event.ifUnset && state != SharedChoice.UNSET) state else SharedChoice.of(event.on)
            val actions = ArrayList<SharedSwitchAction>(2)
            if (next != state) actions.add(SharedSwitchAction.NotifyApp(next.isOn, event.ifUnset))
            actions.add(SharedSwitchAction.SendState(next))
            SharedSwitchStep(next, actions)
        }
    }
}

/**
 * The shell's one copy of a shared switch, used by every session and the app's
 * pushes. Off until the app pushes its stored choice (fail closed).
 */
class SharedSwitch(initial: SharedChoice = SharedChoice.UNKNOWN) {
    @Volatile var state: SharedChoice = initial
        private set

    val isOn: Boolean get() = state.isOn

    /** Applies [event] and answers the actions the caller performs. */
    @Synchronized
    fun apply(event: SharedSwitchEvent): List<SharedSwitchAction> {
        val step = SharedSwitches.transition(state, event)
        state = step.state
        return step.actions
    }
}
