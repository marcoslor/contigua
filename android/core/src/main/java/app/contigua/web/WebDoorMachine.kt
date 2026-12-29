package app.contigua.web

import java.net.Inet4Address
import java.net.InetAddress

/** The phone's address on its Wi-Fi or Ethernet, and Android's number for that network. */
data class WebPlace(val address: String, val network: Long)

/**
 * Where browsers can call, among the addresses of the phone's local networks: [now] for as long as it is there, else an IPv4
 * address, else an IPv6 one that is good beyond its own link.
 */
fun bestPlace(networks: List<Pair<Long, List<InetAddress>>>, now: WebPlace?): WebPlace? {
    val all = networks.flatMap { (network, own) ->
        own.filterNot { it.isLinkLocalAddress || it.isLoopbackAddress || it.isAnyLocalAddress || it.isMulticastAddress }
            .sortedBy { it !is Inet4Address }.map { it to WebPlace(it.hostAddress!!.substringBefore('%'), network) }
    }
    return all.find { it.second == now }?.second ?: all.minByOrNull { if (it.first is Inet4Address) 0 else 1 }?.second
}

/** The one UDP port browsers call (docs/specs/web.md "The door", WEB-10). */
sealed interface DoorState {
    data object Closed : DoorState
    /** [failures]: how often in a row the port was taken before this try. */
    data class Open(val at: WebPlace, val failures: Int = 0) : DoorState
    data class Waiting(val at: WebPlace, val failures: Int) : DoorState
}

sealed interface DoorEvent {
    /** Null while nobody may call, or there is no network to call on. */
    data class Wanted(val at: WebPlace?) : DoorEvent
    data object Failed : DoorEvent
    data object Due : DoorEvent
}

sealed interface DoorAction {
    /** [otherPort]: than the one it had. */
    data class Listen(val at: WebPlace, val otherPort: Boolean) : DoorAction
    /** The connections of the door that was open; what they ran on has gone. */
    data object EndCalls : DoorAction
    data object Hush : DoorAction
    data class Wait(val ms: Long) : DoorAction
    data object CancelWait : DoorAction
}

object DoorMachine {
    private val WAITS = longArrayOf(1_000, 5_000, 30_000, 300_000)

    fun wait(failures: Int): Long = WAITS[(failures - 1).coerceIn(0, WAITS.size - 1)]

    fun step(state: DoorState, event: DoorEvent): Pair<DoorState, List<DoorAction>> {
        val same = state to emptyList<DoorAction>()
        fun open(at: WebPlace) = DoorState.Open(at) to listOf(DoorAction.Listen(at, otherPort = false))
        return when (state) {
            DoorState.Closed -> if (event is DoorEvent.Wanted && event.at != null) open(event.at) else same
            is DoorState.Open -> when (event) {
                is DoorEvent.Wanted -> when (event.at) {
                    null -> DoorState.Closed to listOf(DoorAction.Hush, DoorAction.EndCalls)
                    state.at -> same
                    else -> open(event.at).let { (next, actions) -> next to listOf(DoorAction.Hush, DoorAction.EndCalls) + actions }
                }
                DoorEvent.Failed -> DoorState.Waiting(state.at, state.failures + 1) to listOf(DoorAction.Wait(wait(state.failures + 1)))
                DoorEvent.Due -> same
            }
            is DoorState.Waiting -> when (event) {
                is DoorEvent.Wanted -> when (event.at) {
                    null -> DoorState.Closed to listOf(DoorAction.CancelWait)
                    state.at -> same
                    else -> open(event.at).let { (next, actions) -> next to listOf(DoorAction.CancelWait) + actions }
                }
                DoorEvent.Failed -> same
                // Once more on its own port, which browsers know: a connection that is ending may still hold it.
                DoorEvent.Due -> DoorState.Open(state.at, state.failures) to listOf(DoorAction.Listen(state.at, otherPort = state.failures > 1))
            }
        }
    }
}

/** When the phone writes its card for the browsers it has paired (docs/specs/web.md "The card"). */
sealed interface CardState {
    data object Still : CardState
    data object Settling : CardState
    data class Writing(val failures: Int, val again: Boolean = false) : CardState
    data class Waiting(val failures: Int) : CardState
}

sealed interface CardEvent {
    /** The address, the port or the browsers are not what they were. */
    data object Changed : CardEvent
    data object Due : CardEvent
    data object Written : CardEvent
    data object Failed : CardEvent
    /** The door is closed: there is nothing to say. */
    data object Shut : CardEvent
}

sealed interface CardAction {
    data object Write : CardAction
    data class Wait(val ms: Long) : CardAction
    data object CancelWait : CardAction
}

object CardMachine {
    const val SETTLE_MS = 2_000L
    private val WAITS = longArrayOf(5_000, 30_000, 120_000, 600_000, 3_600_000)

    fun wait(failures: Int): Long = WAITS[(failures - 1).coerceIn(0, WAITS.size - 1)]

    fun step(state: CardState, event: CardEvent): Pair<CardState, List<CardAction>> {
        val same = state to emptyList<CardAction>()
        val settle = CardAction.Wait(SETTLE_MS)
        return when (state) {
            CardState.Still -> if (event == CardEvent.Changed) CardState.Settling to listOf(settle) else same
            CardState.Settling -> when (event) {
                CardEvent.Changed -> CardState.Settling to listOf(CardAction.CancelWait, settle)
                CardEvent.Due -> CardState.Writing(0) to listOf(CardAction.Write)
                CardEvent.Shut -> CardState.Still to listOf(CardAction.CancelWait)
                CardEvent.Written, CardEvent.Failed -> same
            }
            is CardState.Writing -> when (event) {
                CardEvent.Changed -> state.copy(again = true) to emptyList()
                CardEvent.Written -> if (state.again) CardState.Settling to listOf(settle) else CardState.Still to emptyList()
                CardEvent.Failed ->
                    if (state.again) CardState.Settling to listOf(settle)
                    else CardState.Waiting(state.failures + 1) to listOf(CardAction.Wait(wait(state.failures + 1)))
                CardEvent.Shut -> CardState.Still to emptyList()
                CardEvent.Due -> same
            }
            is CardState.Waiting -> when (event) {
                CardEvent.Changed -> CardState.Settling to listOf(CardAction.CancelWait, settle)
                CardEvent.Due -> CardState.Writing(state.failures) to listOf(CardAction.Write)
                CardEvent.Shut -> CardState.Still to listOf(CardAction.CancelWait)
                CardEvent.Written, CardEvent.Failed -> same
            }
        }
    }
}
