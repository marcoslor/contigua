package app.contigua.ui

import app.contigua.app.distinctNames

/**
 * The paired-Mac list as the home screen renders it: the row of each Mac with a
 * live session is marked, so it says "In touch" instead of a stale time.
 *
 * The live Macs are first, the last of [live] (client ids in the order they
 * connected) on top, then the most recently connected; a Mac that has never
 * connected (0) is last. Two Macs with one name are told apart as everywhere
 * the phone names them (PAIR-46). A phone that has paired with many Macs otherwise hides
 * the connected one below the fold, where nobody looks for it.
 * Pure so the mapping is JVM-testable.
 */
fun pairedRows(paired: List<PairedMacUi>, live: List<String>): List<PairedMacUi> {
    val names = distinctNames(paired.map { it.clientId to it.name })
    return paired
        .map { it.copy(name = names.getValue(it.clientId), connected = it.clientId in live) }
        .sortedWith(
            compareByDescending<PairedMacUi> { live.indexOf(it.clientId) }
                .thenByDescending { it.lastConnected },
        )
}

/** Relative times only change on the minute, so one refresh per minute is enough. */
const val RELATIVE_TICK_MS = 60_000L

/** The next whole minute after [now]; the screen's relative-time ticker wakes then. */
fun nextRelativeTick(now: Long): Long = (now / RELATIVE_TICK_MS + 1) * RELATIVE_TICK_MS
