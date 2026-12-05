package app.contigua.server

/**
 * `ui.scroll` (docs/PROTOCOL.md "UI tree" item 11, MCP-118): the pure decision
 * from a node of the latest read, refreshed now, to one accessibility scroll
 * action or a closed refusal code. No touch is injected: the app scrolls itself,
 * one page with no fling, or brings a node on screen.
 *
 * The rule, first match answers:
 * - no such key in the latest read, or `refresh()` failed: `gone`;
 * - `action` not `forward`, `backward` or `show`: `not_supported`;
 * - `forward`/`backward` on a node that lists the action: perform it, `moved` is
 *   what the platform returned;
 * - `forward`/`backward` on a node that is scrollable but does not list it now (a
 *   list at its end lists no `ACTION_SCROLL_FORWARD`): `moved: false`, nothing
 *   performed;
 * - `forward`/`backward` on a node that is neither: `not_supported`;
 * - `show` on a node that lists `ACTION_SHOW_ON_SCREEN`: perform it, `moved` is
 *   what the platform returned; one that does not list it: `not_supported`.
 */
object UiScroll {

    const val FORWARD = "forward"
    const val BACKWARD = "backward"
    const val SHOW = "show"

    /** The actions item 11 takes. */
    val ACTIONS = setOf(FORWARD, BACKWARD, SHOW)

    const val GONE = "gone"
    const val NOT_SUPPORTED = "not_supported"

    /** A node from the latest read of the display: refreshed, then acted on. */
    interface Target {
        /** `AccessibilityNodeInfo.refresh()`: false when the node no longer exists. */
        fun refresh(): Boolean

        /** `isScrollable` after [refresh]. */
        fun scrollable(): Boolean

        /** Whether the node's action list holds [action] (one of [ACTIONS]) after [refresh]. */
        fun offers(action: String): Boolean

        /** `performAction` of [action]'s platform id: what the platform returned. */
        fun perform(action: String): Boolean
    }

    sealed class Outcome {
        /** `ok: true`; [performed] says whether an action was performed (for the log). */
        data class Done(val moved: Boolean, val performed: Boolean) : Outcome()

        data class Refused(val code: String, val sentence: String) : Outcome()
    }

    /** Decides and runs a scroll of [target] (null: the key names nothing in the latest read). */
    fun scroll(target: Target?, action: String?): Outcome {
        if (target == null || !target.refresh()) return Outcome.Refused(GONE, "That element is no longer on the screen.")
        if (action !in ACTIONS) return Outcome.Refused(NOT_SUPPORTED, "ui.scroll takes forward, backward or show.")
        val a = action!!
        if (target.offers(a)) return Outcome.Done(moved = target.perform(a), performed = true)
        if (a != SHOW && target.scrollable()) return Outcome.Done(moved = false, performed = false)
        return Outcome.Refused(
            NOT_SUPPORTED,
            if (a == SHOW) "That element cannot be brought on screen." else "That element does not scroll.",
        )
    }

    /** The reply body for [outcome], before `t`, `stream` and `seq`. */
    fun reply(outcome: Outcome): LinkedHashMap<String, Any?> = when (outcome) {
        is Outcome.Done -> linkedMapOf("ok" to true, "moved" to outcome.moved)
        is Outcome.Refused -> UiTree.failure(outcome.code, outcome.sentence)
    }
}

/**
 * The shell side of `ui.scroll`: a [UiTreeSource] that can also scroll a node.
 * Blocking: the session calls it off the reader thread, under the one-`ui.*` rule.
 */
interface UiScrollSource {
    /** Resolves [k] against [displayId]'s latest read and scrolls it (item 11). */
    fun scroll(displayId: Int, k: Int, action: String?): UiScroll.Outcome
}
