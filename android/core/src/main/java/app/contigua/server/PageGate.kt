package app.contigua.server

/**
 * The Display-0 webpage switch (SHARE-24, PHONE-31): whether a `page.front`
 * may read the page in front on the phone's own screen. The phone owns the
 * persisted value (default off); the Mac mirrors it. One switch, two places
 * to flip it, so it is one machine.
 */
enum class PageGate {
    OFF, ON;

    val isOn: Boolean get() = this == ON

    companion object {
        fun of(on: Boolean): PageGate = if (on) ON else OFF
    }
}

sealed interface PageGateEvent {
    /** A session reached `welcome`: the Mac hears the phone's value. */
    data object Welcome : PageGateEvent

    /** The person flipped the Home screen switch (or the app pushed its stored value). */
    data class PhoneSaid(val on: Boolean) : PageGateEvent

    /** `page.enable` arrived from the Mac's Settings ▸ Browser switch. */
    data class MacSaid(val on: Boolean) : PageGateEvent
}

sealed interface PageGateAction {
    /** `{"t":"page.state","on":on}` on the live session, if there is one. */
    data class SendState(val on: Boolean) : PageGateAction

    /** Tell the app process, which persists the value and moves the Home switch. */
    data class NotifyApp(val on: Boolean) : PageGateAction
}

data class PageGateStep(val state: PageGate, val actions: List<PageGateAction>)

object PageGates {

    /**
     * The one transition. The phone's own flip changes the value and tells the
     * Mac only when it changed; the Mac's flip changes the value, tells the app
     * only when it changed, and is always answered with `page.state`, so the
     * Mac's switch settles on the phone's word.
     */
    fun transition(state: PageGate, event: PageGateEvent): PageGateStep = when (event) {
        is PageGateEvent.Welcome -> PageGateStep(state, listOf(PageGateAction.SendState(state.isOn)))
        is PageGateEvent.PhoneSaid -> {
            val next = PageGate.of(event.on)
            PageGateStep(next, if (next == state) emptyList() else listOf(PageGateAction.SendState(next.isOn)))
        }
        is PageGateEvent.MacSaid -> {
            val next = PageGate.of(event.on)
            val actions = ArrayList<PageGateAction>(2)
            if (next != state) actions.add(PageGateAction.NotifyApp(next.isOn))
            actions.add(PageGateAction.SendState(next.isOn))
            PageGateStep(next, actions)
        }
    }
}

/**
 * The shell's one copy of the switch, shared by every session and the app's
 * pushes. Starts off: until the app pushes its stored value nothing on display
 * 0 is read (fail closed).
 */
class PageReadingSwitch(initial: PageGate = PageGate.OFF) {
    @Volatile var state: PageGate = initial
        private set

    val isOn: Boolean get() = state.isOn

    /** Applies [event] and answers the actions the caller performs. */
    @Synchronized
    fun apply(event: PageGateEvent): List<PageGateAction> {
        val step = PageGates.transition(state, event)
        state = step.state
        return step.actions
    }
}
