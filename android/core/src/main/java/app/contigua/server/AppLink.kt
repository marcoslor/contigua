package app.contigua.server

/**
 * The shell service's copy of what the app process vouches for: the phone's TLS
 * identity and the Macs it trusts (docs/design/e2ee.md §10). The app owns both;
 * the shell only holds them while the app is alive, because a shell-UID service
 * outlives an app whose data was cleared (the confirmed bug: the Mac kept its
 * session after Settings ▸ Apps ▸ Clear data).
 *
 * One state machine, one pure transition function. States are "the app has not
 * vouched" (nothing may be served) and "the app vouched for exactly this".
 * A push that matches the current identity and paired set keeps everything; a
 * different identity, a push with no identity, or the app's binder dying drops
 * every live session and replaces the cached pairing state; a Mac that left the
 * paired set loses its own session, and one that joined it changes nothing.
 */
object AppLink {

    /** What the app last vouched for. */
    sealed interface State {
        /**
         * No live app: no identity, no trusted Macs, nothing served. The TCP
         * socket may stay bound; every connection is refused before TLS.
         */
        data object Unlinked : State

        /** The app's current identity and paired Macs. */
        data class Linked(
            /** SHA-256 of the identity's 65-byte point (64 lowercase hex). */
            val identityFp: String,
            val certPem: String,
            val keyP8: String,
            val pairs: List<PairedClient>,
        ) : State
    }

    /** What the host does after a transition; the machine performs no side effects. */
    sealed interface Action {
        /**
         * Tell the Macs they were forgotten, on their still-authenticated
         * sessions, before the drop (PAIR-30). Set of client ids, or null
         * when the identity rotated and every Mac is gone.
         */
        data class NOTIFY_FORGOTTEN(val macClientIds: Set<String>?) : Action

        /** Close the sessions of these Macs only, by the fingerprints they were pinned with (PAIR-30). */
        data class DROP_MACS(val macFps: Set<String>) : Action

        /** Close every live session at once (a new one needs a fresh app push). */
        data object DROP_SESSIONS : Action

        /** Drop the cached TLS material built from the old identity. */
        data object FORGET_CACHE : Action
    }

    sealed interface Event {
        /**
         * `setPairedClients`: the app's identity fingerprint and paired set, on
         * every bind and every change. An empty [identityFp] means the app has
         * no identity (generation failed): the same as it being gone.
         */
        data class AppPushed(
            val identityFp: String,
            val certPem: String,
            val keyP8: String,
            val pairs: List<PairedClient>,
        ) : Event

        /** The app process died (clear data, uninstall, a kill): its binder died. */
        data object AppGone : Event

        /** This phone completed a pairing; the app stores it and pushes back next. */
        data class PhonePaired(val client: PairedClient) : Event
    }

    data class Transition(val state: State, val actions: List<Action>)

    /** The pure transition: (state, event) -> (state, actions). */
    fun transition(state: State, event: Event): Transition = when (event) {
        is Event.AppPushed -> {
            val noIdentity = event.identityFp.isEmpty() || event.certPem.isEmpty() || event.keyP8.isEmpty()
            if (noIdentity) {
                gone(state)
            } else when (state) {
                State.Unlinked -> Transition(linked(event), emptyList())
                is State.Linked -> if (state.sameVouch(event)) {
                    Transition(linked(event), emptyList())
                } else {
                    // PAIR-30: the person's forget reaches a live session
                    // before the push's drop. A rotated identity forgets every
                    // Mac; otherwise only the pins this push took away, and the
                    // other Macs' sessions notice nothing.
                    val gone = state.pairs.filter { old ->
                        event.pairs.none { it.clientId == old.clientId && it.macFpHex == old.macFpHex }
                    }
                    val actions = when {
                        state.identityFp != event.identityFp.lowercase() ->
                            listOf(Action.NOTIFY_FORGOTTEN(null), Action.DROP_SESSIONS, Action.FORGET_CACHE)
                        gone.isNotEmpty() -> listOf(
                            Action.NOTIFY_FORGOTTEN(gone.map { it.clientId }.toSet()),
                            Action.DROP_MACS(gone.map { it.macFpHex.lowercase() }.toSet()),
                        )
                        else -> emptyList()
                    }
                    Transition(linked(event), actions)
                }
            }
        }

        Event.AppGone -> gone(state)

        is Event.PhonePaired -> when (state) {
            State.Unlinked -> Transition(state, emptyList())
            is State.Linked -> {
                val pairs = if (state.pairs.any { it.clientId == event.client.clientId }) {
                    state.pairs.map { if (it.clientId == event.client.clientId) event.client else it }
                } else {
                    state.pairs + event.client
                }
                Transition(state.copy(pairs = pairs), emptyList())
            }
        }
    }

    private fun gone(state: State): Transition = when (state) {
        State.Unlinked -> Transition(state, emptyList())
        is State.Linked -> Transition(State.Unlinked, listOf(Action.DROP_SESSIONS, Action.FORGET_CACHE))
    }

    private fun linked(event: Event.AppPushed): State.Linked = State.Linked(
        identityFp = event.identityFp.lowercase(),
        certPem = event.certPem,
        keyP8 = event.keyP8,
        pairs = event.pairs,
    )

    /**
     * The same identity and the same set of pins. Names and order are display
     * data: a renamed Mac or a reordered list is not a new trust decision.
     */
    private fun State.Linked.sameVouch(event: Event.AppPushed): Boolean =
        identityFp == event.identityFp.lowercase() &&
            pairs.map { it.clientId to it.macFpHex }.toSet() ==
            event.pairs.map { it.clientId to it.macFpHex }.toSet()

    /** A log/`status` name for a state; never includes key material. */
    fun describe(state: State): String = when (state) {
        State.Unlinked -> "unlinked"
        is State.Linked -> "linked(fp=${state.identityFp.take(8)} pairs=${state.pairs.size})"
    }

    fun describe(event: Event): String = when (event) {
        is Event.AppPushed -> "push(fp=${event.identityFp.take(8)} pairs=${event.pairs.size})"
        Event.AppGone -> "app-gone"
        is Event.PhonePaired -> "paired(${event.client.clientId})"
    }
}
