package app.contigua.app

import java.time.Instant
import java.time.LocalTime
import java.time.ZoneId

/**
 * The master connection gate as one state machine (docs/specs/phone-app.md
 * PHONE-27, PHONE-28, PHONE-29): `allow_connections` on, off, or off until a
 * moment the phone turns it back on by itself.
 *
 * The home switch, the status card's Turn on, the ongoing notification's Turn
 * on, the Quick Settings tile, Disconnect (and its Undo), the pause items and
 * the resume alarm all send their event here; the platform side
 * (`ConnectionsControl`) performs the actions and keeps no flag of its own.
 * Nothing here touches Android, so every transition is a JVM test.
 *
 * The stored form is two values: `allow_connections` and
 * `allow_connections_off_until` (epoch ms, 0 when there is no pause). A pause
 * is "off" to everything that reads the gate: the shell refuses every Mac with
 * `connections_off` (PAIR-35), the advertisement stops, and the card says so.
 */
sealed class ConnectionsState {
    /** Macs may connect. */
    data object On : ConnectionsState()

    /** Off until the person turns it on. */
    data object Off : ConnectionsState()

    /** Off, and the phone turns it on by itself at [untilMs] (epoch ms). */
    data class PausedUntil(val untilMs: Long) : ConnectionsState()

    /** A closed token for logs: never a time, so a log cannot date the person's day. */
    fun describe(): String = when (this) {
        On -> "on"
        Off -> "off"
        is PausedUntil -> "paused"
    }

    /** What the gate pushed to the shell says: only [On] lets a Mac in. */
    val allowsConnections: Boolean get() = this == On

    companion object {
        /**
         * The state the two stored values mean. A pause is read back as long
         * as it is stored, even a past one: only [ConnectionsEvent.Due]
         * decides that its moment has come, so reading never writes.
         */
        fun read(allowConnections: Boolean, offUntilMs: Long): ConnectionsState = when {
            allowConnections -> On
            offUntilMs > 0 -> PausedUntil(offUntilMs)
            else -> Off
        }
    }
}

sealed class ConnectionsEvent {
    /**
     * Turn connections on: the home switch, the card's Turn on (or Turn on
     * now), the notification's Turn on, the tile, or Disconnect's Undo.
     */
    data object TurnOn : ConnectionsEvent()

    /** Turn connections off: the home switch, the tile, or Disconnect. */
    data object TurnOff : ConnectionsEvent()

    /** Pause until [untilMs]; [nowMs] is the clock when the person chose it. */
    data class Pause(val untilMs: Long, val nowMs: Long) : ConnectionsEvent()

    /**
     * The clock is [nowMs]: the resume alarm fired, the app came to the
     * front, the service or the tile started, or the phone booted.
     */
    data class Due(val nowMs: Long) : ConnectionsEvent()

    fun describe(): String = when (this) {
        TurnOn -> "turn_on"
        TurnOff -> "turn_off"
        is Pause -> "pause"
        is Due -> "due"
    }
}

sealed class ConnectionsAction {
    /** Write both stored values in one edit. */
    data class Store(val allowConnections: Boolean, val offUntilMs: Long) : ConnectionsAction()

    /** Arm the one resume alarm for [atMs] (inexact, allowed while idle). */
    data class ArmResume(val atMs: Long) : ConnectionsAction()

    /** Cancel the resume alarm. */
    data object CancelResume : ConnectionsAction()

    /**
     * The gate changed: push it to the shell service, fix the advertisement,
     * the ongoing notification, the home and the Quick Settings tile.
     */
    data object Publish : ConnectionsAction()
}

data class ConnectionsStep(val state: ConnectionsState, val actions: List<ConnectionsAction>)

/** The pause lengths the home offers (PHONE-29). */
enum class PauseLength { ONE_HOUR, UNTIL_TOMORROW }

object ConnectionsMachine {
    const val HOUR_MS = 3_600_000L

    /** "Until tomorrow" ends at this local time on the next calendar day. */
    val TOMORROW_AT: LocalTime = LocalTime.of(8, 0)

    private val on = listOf(ConnectionsAction.Store(true, 0), ConnectionsAction.Publish)
    private val off = listOf(ConnectionsAction.Store(false, 0), ConnectionsAction.Publish)
    private val onFromPause = listOf(
        ConnectionsAction.CancelResume,
        ConnectionsAction.Store(true, 0),
        ConnectionsAction.Publish,
    )
    private val offFromPause = listOf(
        ConnectionsAction.CancelResume,
        ConnectionsAction.Store(false, 0),
        ConnectionsAction.Publish,
    )

    private fun pause(untilMs: Long) = listOf(
        ConnectionsAction.Store(false, untilMs),
        ConnectionsAction.ArmResume(untilMs),
        ConnectionsAction.Publish,
    )

    private fun same(state: ConnectionsState) = ConnectionsStep(state, emptyList())

    fun step(state: ConnectionsState, event: ConnectionsEvent): ConnectionsStep = when (state) {
        ConnectionsState.On -> when (event) {
            ConnectionsEvent.TurnOn -> same(state)
            ConnectionsEvent.TurnOff -> ConnectionsStep(ConnectionsState.Off, off)
            is ConnectionsEvent.Pause ->
                if (event.untilMs > event.nowMs) {
                    ConnectionsStep(ConnectionsState.PausedUntil(event.untilMs), pause(event.untilMs))
                } else {
                    // A pause that has already ended is no pause.
                    same(state)
                }
            // Nothing is paused: a stray alarm or a resume changes nothing.
            is ConnectionsEvent.Due -> same(state)
        }

        ConnectionsState.Off -> when (event) {
            ConnectionsEvent.TurnOn -> ConnectionsStep(ConnectionsState.On, on)
            ConnectionsEvent.TurnOff -> same(state)
            // A pause is offered only while connections are on; off is already
            // stricter than any pause, and the person's off is never shortened.
            is ConnectionsEvent.Pause -> same(state)
            is ConnectionsEvent.Due -> same(state)
        }

        is ConnectionsState.PausedUntil -> when (event) {
            ConnectionsEvent.TurnOn -> ConnectionsStep(ConnectionsState.On, onFromPause)
            // Off for good: the pause's end no longer turns it on.
            ConnectionsEvent.TurnOff -> ConnectionsStep(ConnectionsState.Off, offFromPause)
            is ConnectionsEvent.Pause ->
                if (event.untilMs > event.nowMs) {
                    // A new end replaces the old one; the alarm moves with it.
                    ConnectionsStep(ConnectionsState.PausedUntil(event.untilMs), pause(event.untilMs))
                } else {
                    same(state)
                }
            is ConnectionsEvent.Due ->
                if (event.nowMs >= state.untilMs) {
                    ConnectionsStep(ConnectionsState.On, onFromPause)
                } else {
                    // Early (a resume, a boot that cleared the alarm): arm it again.
                    ConnectionsStep(state, listOf(ConnectionsAction.ArmResume(state.untilMs)))
                }
        }
    }

    /** When a pause of [length] chosen at [nowMs] in [zone] ends. */
    fun pauseEnd(length: PauseLength, nowMs: Long, zone: ZoneId): Long = when (length) {
        PauseLength.ONE_HOUR -> nowMs + HOUR_MS
        PauseLength.UNTIL_TOMORROW -> Instant.ofEpochMilli(nowMs).atZone(zone).toLocalDate()
            .plusDays(1)
            .atTime(TOMORROW_AT)
            .atZone(zone)
            .toInstant()
            .toEpochMilli()
    }
}

/** What the Quick Settings tile shows (PHONE-27). */
enum class TileKind {
    /** Active: "Connections on". */
    ON,

    /** Inactive: "Connections off". */
    OFF,

    /** Inactive: "Back on at <time>". */
    PAUSED,
}

data class TileUi(
    val kind: TileKind,
    /** The pause's end while [TileKind.PAUSED]; null otherwise. */
    val untilMs: Long? = null,
) {
    /** Only "on" is the tile's active state. */
    val active: Boolean get() = kind == TileKind.ON
}

object ConnectionsTile {
    fun ui(state: ConnectionsState): TileUi = when (state) {
        ConnectionsState.On -> TileUi(TileKind.ON)
        ConnectionsState.Off -> TileUi(TileKind.OFF)
        is ConnectionsState.PausedUntil -> TileUi(TileKind.PAUSED, state.untilMs)
    }

    /**
     * The event a tap sends, or null for none. Turning connections off always
     * works; turning them on from the lock screen of a secured phone does
     * nothing, so a phone that left the person's hand cannot be opened to Macs
     * without its unlock (the phone stays locked: Contigua never asks for it).
     */
    fun tap(state: ConnectionsState, securelyLocked: Boolean): ConnectionsEvent? = when (state) {
        ConnectionsState.On -> ConnectionsEvent.TurnOff
        ConnectionsState.Off, is ConnectionsState.PausedUntil ->
            if (securelyLocked) null else ConnectionsEvent.TurnOn
    }
}
