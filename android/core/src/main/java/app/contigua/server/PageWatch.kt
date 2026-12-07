package app.contigua.server

/**
 * Webpage continuity (SHARE-26, docs/PROTOCOL.md "Current webpage" item 7):
 * the phone pushes `page.seen` as the person moves between pages and tabs in a
 * browser, so the Mac's Phone ▸ Recent Pages can offer them (MENU-22).
 *
 * One pure machine, `(state, event) -> (state, actions)`. It is driven only by
 * events — the system's task-stack callbacks, the Display-0 switch, the lock
 * and screen, a streamed window's browser coming on top — and never by a
 * clock of its own: with nothing happening it arms nothing and reads nothing.
 *
 * - A burst of callbacks for one target (a page load renames its task several
 *   times) arms one [DEBOUNCE_MS] timer; the read runs when it fires, so a
 *   burst costs at most one read.
 * - One read at a time across every target. A callback for the target being
 *   read marks it [PageWatchState.queued]; a timer that fires while another
 *   target is read queues it too; each queued target is armed again when the
 *   read ends, so the newest page is always read once more.
 * - The phone's own screen ([PageTarget.Phone]) is read only while the
 *   Display-0 switch is on, the phone is unlocked and its screen is lit
 *   (SHARE-25). Turning the switch on reads at once; unlocking or lighting
 *   the screen arms a read. A streamed window ([PageTarget.Stream]) is
 *   already on the Mac, so it needs no switch.
 * - A page is pushed only when it differs from the last one pushed for that
 *   target: another URL, or the same URL with a new title. The last page is
 *   forgotten when the switch turns off, the phone locks or goes dark (for the
 *   phone's own screen), a stream closes, or the session ends, so the next
 *   visit pushes cleanly.
 */
sealed interface PageTarget {
    /** The phone's own screen (display 0, the Phone Mirror included). */
    data object Phone : PageTarget

    /** A streamed app, link or handoff window. */
    data class Stream(val stream: Int) : PageTarget
}

/** What one read found; the session maps a probe's answer onto it. */
sealed interface PageReadOutcome {
    /** A page the phone may send: [url] passed [PageUrl]; [title] passed [PageTitle]. */
    data class Seen(val url: String, val title: String?) : PageReadOutcome

    /** No page (not a browser, a private tab, a refused URL, no reader). */
    data object Nothing : PageReadOutcome

    /** An explicit `page.front` read was running: try again later, never alongside it. */
    data object Busy : PageReadOutcome
}

data class PageWatchState(
    /** The session is live and its task listener runs. */
    val live: Boolean = false,
    /** The Display-0 switch ([PageGate]). */
    val gate: Boolean = false,
    /** The phone is known unlocked (an unread state counts as locked). */
    val unlocked: Boolean = false,
    /** Display 0 is known lit (an unread state counts as dark). */
    val screenOn: Boolean = false,
    /** Each armed target's timer id; a fire with another id is stale. */
    val armed: Map<PageTarget, Int> = emptyMap(),
    /** The next timer id. */
    val nextTimer: Int = 1,
    /** The target being read, if any. */
    val reading: PageTarget? = null,
    /** The running read's target was forgotten while it ran: its answer is dropped. */
    val discard: Boolean = false,
    /** Targets to arm again when the read ends, in order. */
    val queued: List<PageTarget> = emptyList(),
    /** The last page pushed for each target. */
    val last: Map<PageTarget, PageReadOutcome.Seen> = emptyMap(),
) {
    val phoneOpen: Boolean get() = live && gate && unlocked && screenOn

    fun eligible(target: PageTarget): Boolean = when (target) {
        PageTarget.Phone -> phoneOpen
        is PageTarget.Stream -> live
    }
}

sealed interface PageWatchEvent {
    /** The task listener runs: the session's switch, lock and screen as known now. */
    data class Start(val gate: Boolean, val unlocked: Boolean, val screenOn: Boolean) : PageWatchEvent

    /** A task-stack callback, or a streamed window's browser came on top. */
    data class Poke(val target: PageTarget) : PageWatchEvent

    /** The Display-0 switch changed (either side). */
    data class GateChanged(val on: Boolean) : PageWatchEvent

    /** The phone's lock or display-0 power changed. */
    data class DeviceChanged(val unlocked: Boolean, val screenOn: Boolean) : PageWatchEvent

    /** An [PageWatchAction.Arm] timer fired. */
    data class TimerFired(val target: PageTarget, val timer: Int) : PageWatchEvent

    /** A [PageWatchAction.Read] finished. */
    data class ReadDone(val target: PageTarget, val outcome: PageReadOutcome) : PageWatchEvent

    /** A stream closed. */
    data class StreamClosed(val stream: Int) : PageWatchEvent

    /** The session ended. */
    data object Stop : PageWatchEvent
}

sealed interface PageWatchAction {
    /** Fire [PageWatchEvent.TimerFired] with [timer] after [delayMs]. */
    data class Arm(val target: PageTarget, val timer: Int, val delayMs: Long) : PageWatchAction

    /** Read [target]'s page now, then report [PageWatchEvent.ReadDone]. */
    data class Read(val target: PageTarget) : PageWatchAction

    /** Send `page.seen`. */
    data class Push(val target: PageTarget, val url: String, val title: String?) : PageWatchAction
}

data class PageWatchStep(val state: PageWatchState, val actions: List<PageWatchAction>)

object PageWatch {
    /** How long a burst of callbacks for one target is gathered before its one read. */
    const val DEBOUNCE_MS = 500L

    fun transition(state: PageWatchState, event: PageWatchEvent, debounceMs: Long = DEBOUNCE_MS): PageWatchStep {
        if (!state.live && event !is PageWatchEvent.Start) return PageWatchStep(state, emptyList())
        return when (event) {
            is PageWatchEvent.Start -> start(state, event)
            is PageWatchEvent.Poke -> poke(state, event.target, debounceMs)
            is PageWatchEvent.GateChanged -> gate(state, event.on)
            is PageWatchEvent.DeviceChanged -> device(state, event, debounceMs)
            is PageWatchEvent.TimerFired -> fired(state, event)
            is PageWatchEvent.ReadDone -> done(state, event, debounceMs)
            is PageWatchEvent.StreamClosed -> PageWatchStep(forget(state, PageTarget.Stream(event.stream)), emptyList())
            PageWatchEvent.Stop -> PageWatchStep(PageWatchState(), emptyList())
        }
    }

    private fun start(state: PageWatchState, event: PageWatchEvent.Start): PageWatchStep {
        if (state.live) return PageWatchStep(state, emptyList())
        val next = PageWatchState(live = true, gate = event.gate, unlocked = event.unlocked, screenOn = event.screenOn)
        // The page already open when the Mac connects is the first one seen.
        return if (next.phoneOpen) readNow(next, PageTarget.Phone) else PageWatchStep(next, emptyList())
    }

    private fun poke(state: PageWatchState, target: PageTarget, debounceMs: Long): PageWatchStep {
        if (!state.eligible(target)) return PageWatchStep(state, emptyList())
        if (state.reading == target) {
            if (target in state.queued) return PageWatchStep(state, emptyList())
            return PageWatchStep(state.copy(queued = state.queued + target), emptyList())
        }
        if (target in state.armed || target in state.queued) return PageWatchStep(state, emptyList())
        return arm(state, target, debounceMs)
    }

    private fun gate(state: PageWatchState, on: Boolean): PageWatchStep {
        if (on == state.gate) return PageWatchStep(state, emptyList())
        if (!on) return PageWatchStep(forget(state.copy(gate = false), PageTarget.Phone), emptyList())
        val next = state.copy(gate = true)
        // The person just switched it on: the open tab shows up at once.
        return if (next.phoneOpen) readNow(next, PageTarget.Phone) else PageWatchStep(next, emptyList())
    }

    private fun device(state: PageWatchState, event: PageWatchEvent.DeviceChanged, debounceMs: Long): PageWatchStep {
        val was = state.phoneOpen
        val next = state.copy(unlocked = event.unlocked, screenOn = event.screenOn)
        return when {
            was && !next.phoneOpen -> PageWatchStep(forget(next, PageTarget.Phone), emptyList())
            !was && next.phoneOpen -> poke(next, PageTarget.Phone, debounceMs)
            else -> PageWatchStep(next, emptyList())
        }
    }

    private fun fired(state: PageWatchState, event: PageWatchEvent.TimerFired): PageWatchStep {
        if (state.armed[event.target] != event.timer) return PageWatchStep(state, emptyList())
        val next = state.copy(armed = state.armed - event.target)
        if (!next.eligible(event.target)) return PageWatchStep(next, emptyList())
        if (next.reading != null) {
            if (event.target in next.queued) return PageWatchStep(next, emptyList())
            return PageWatchStep(next.copy(queued = next.queued + event.target), emptyList())
        }
        return PageWatchStep(next.copy(reading = event.target), listOf(PageWatchAction.Read(event.target)))
    }

    private fun done(state: PageWatchState, event: PageWatchEvent.ReadDone, debounceMs: Long): PageWatchStep {
        if (state.reading != event.target) return PageWatchStep(state, emptyList())
        var next = state.copy(reading = null, discard = false)
        val actions = ArrayList<PageWatchAction>()
        val target = event.target
        // A switch turned off, a lock or a closed stream during the read drops it.
        if (!state.discard && next.eligible(target)) {
            when (val outcome = event.outcome) {
                is PageReadOutcome.Seen -> {
                    val previous = next.last[target]
                    if (isNew(previous, outcome)) {
                        val kept = if (outcome.title == null && previous?.url == outcome.url) previous else outcome
                        next = next.copy(last = next.last + (target to kept))
                        actions += PageWatchAction.Push(target, outcome.url, kept.title)
                    }
                }
                PageReadOutcome.Nothing -> Unit
                // The person's own `page.front` was reading: this read waits its turn.
                PageReadOutcome.Busy -> if (target !in next.queued) next = next.copy(queued = next.queued + target)
            }
        }
        val waiting = next.queued
        next = next.copy(queued = emptyList())
        for (queued in waiting) {
            if (!next.eligible(queued) || queued in next.armed) continue
            val step = arm(next, queued, debounceMs)
            next = step.state
            actions += step.actions
        }
        return PageWatchStep(next, actions)
    }

    /** Another URL, or the same URL with a title it did not have. */
    private fun isNew(previous: PageReadOutcome.Seen?, seen: PageReadOutcome.Seen): Boolean =
        previous == null || previous.url != seen.url || (seen.title != null && seen.title != previous.title)

    private fun arm(state: PageWatchState, target: PageTarget, debounceMs: Long): PageWatchStep {
        val id = state.nextTimer
        return PageWatchStep(
            state.copy(armed = state.armed + (target to id), nextTimer = id + 1),
            listOf(PageWatchAction.Arm(target, id, debounceMs)),
        )
    }

    /** Read [target] now, or right after the read that is running. */
    private fun readNow(state: PageWatchState, target: PageTarget): PageWatchStep {
        val clean = state.copy(armed = state.armed - target)
        if (clean.reading == target) {
            // The running read was dropped (the switch went off and on again): read once more after it.
            if (!clean.discard || target in clean.queued) return PageWatchStep(clean, emptyList())
            return PageWatchStep(clean.copy(queued = clean.queued + target), emptyList())
        }
        if (clean.reading != null) {
            if (target in clean.queued) return PageWatchStep(clean, emptyList())
            return PageWatchStep(clean.copy(queued = clean.queued + target), emptyList())
        }
        return PageWatchStep(clean.copy(reading = target), listOf(PageWatchAction.Read(target)))
    }

    /** Drops [target]'s timer, queue entry and last page; a running read is dropped when it ends. */
    private fun forget(state: PageWatchState, target: PageTarget): PageWatchState = state.copy(
        armed = state.armed - target,
        queued = state.queued - target,
        last = state.last - target,
        discard = state.discard || state.reading == target,
    )
}
