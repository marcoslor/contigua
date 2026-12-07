package app.contigua.server

/**
 * The phone's task-arrival machine (WIN-44, WIN-48, WIN-49, WIN-89).
 *
 * Inputs are the system's task-stack callbacks, the phone's own launches and
 * moves, the open app streams, and what the session read about a task another
 * app put on a streamed display. Outputs are one `window.task` report, a
 * redirect of that task to the window that already shows its app, a task
 * probe, a `moved_to_phone` close, an `app_exited` close, or nothing. The
 * transition is pure; the session performs the actions.
 *
 * Two states only: `Idle` (no app stream is open, so nothing can be reported)
 * and `Watching`. Everything else is a fact about the open streams and the
 * task ids already seen, not a mode.
 */
internal enum class TaskArrivalPhase { IDLE, WATCHING }

internal data class ArrivalStream(
    val stream: Int,
    val displayId: Int,
    val pkg: String,
    val taskId: Int,
)

/** A task on a display: the key of WIN-89's per-display facts. */
internal data class DisplayTask(val displayId: Int, val taskId: Int)

internal sealed class TaskArrivalEvent {
    data class StreamOpened(
        val stream: Int,
        val displayId: Int,
        val pkg: String,
        val taskId: Int,
    ) : TaskArrivalEvent()

    /** The stream's task id was learned after the open (`window.opened`). */
    data class StreamTask(val stream: Int, val taskId: Int) : TaskArrivalEvent()

    /**
     * WIN-89: a link window settled on its resolved app; from now on another
     * launchable app arriving on its display leaves for a window of its own.
     */
    data class StreamResolved(val stream: Int, val pkg: String, val taskId: Int) : TaskArrivalEvent()

    data class StreamClosed(val stream: Int) : TaskArrivalEvent()

    /** The phone's own launch starts (window.open / window.launch). */
    data class OwnLaunchStarted(val pkg: String) : TaskArrivalEvent()

    /** ...and finishes, with the id it created when the phone could read one. */
    data class OwnLaunchFinished(val pkg: String, val taskId: Int) : TaskArrivalEvent()

    /**
     * The phone moved a task itself (task.continue, window.adopt), onto
     * [displayId] when it knows it: that display change is the phone's own and
     * never a cross-app arrival (WIN-89).
     */
    data class OwnMove(val taskId: Int, val displayId: Int = NO_DISPLAY) : TaskArrivalEvent()

    data class Created(val taskId: Int, val pkg: String?, val nowMs: Long) : TaskArrivalEvent()

    data class DisplayChanged(val taskId: Int, val displayId: Int, val nowMs: Long) : TaskArrivalEvent()

    /**
     * `onTaskMovedToFront` (WIN-89): a task came to the front of [displayId];
     * [pkg] is its root package when the callback named one.
     */
    data class MovedToFront(val taskId: Int, val displayId: Int, val pkg: String?, val nowMs: Long) :
        TaskArrivalEvent()

    /**
     * WIN-89: the session read that task [taskId] of app [pkg] (its root
     * package) is on [displayId], a streamed app display, and judged whether
     * the task may leave it ([eligible]: a launchable app that is not the
     * home screen, SystemUI or Contigua).
     */
    data class ForeignTask(
        val displayId: Int,
        val taskId: Int,
        val pkg: String,
        val eligible: Boolean,
        val nowMs: Long,
    ) : TaskArrivalEvent()

    /**
     * WIN-89: the title poll read the stream's own task on top of [displayId]
     * again: another app's task that has been settled there for a while is no
     * longer in front, so its next arrival counts again.
     */
    data class StreamOnTop(val displayId: Int, val nowMs: Long) : TaskArrivalEvent()

    /**
     * WIN-89: a probed task was not on another app's display (e.g. display 0
     * for a browser's New window, or the probe found no task); resolves any
     * deferred same-app report (WIN-44) without racing a cross-app redirect.
     */
    data class TaskLocation(val taskId: Int, val displayId: Int, val pkg: String?, val nowMs: Long) :
        TaskArrivalEvent()

    /** WIN-89: the session's redirect of [taskId] to [targetStream] ended. */
    data class RedirectDone(val targetStream: Int, val taskId: Int, val moved: Boolean, val nowMs: Long) :
        TaskArrivalEvent()

    data class Removed(val taskId: Int) : TaskArrivalEvent()

    /**
     * The answer to [TaskArrivalAction.ProbeDisplay] when the display has a
     * task but its top id could not be read; a readable top task answers with
     * [StreamTask] instead, and an empty display with [DisplayEmpty].
     */
    data class MoveCheck(val stream: Int, val displayStillHasTask: Boolean) : TaskArrivalEvent()

    /** The session's own exit poll found the stream's display empty. */
    data class DisplayEmpty(val stream: Int, val nowMs: Long) : TaskArrivalEvent()

    companion object {
        /** [OwnMove] without a known target display. */
        const val NO_DISPLAY = -1
    }
}

internal sealed class TaskArrivalAction {
    data class Report(val stream: Int, val taskId: Int, val pkg: String) : TaskArrivalAction()
    data class CloseMovedToPhone(val stream: Int) : TaskArrivalAction()
    data class CloseAppExited(val stream: Int) : TaskArrivalAction()
    data class ProbeDisplay(val stream: Int, val displayId: Int) : TaskArrivalAction()

    /**
     * WIN-89: read where task [taskId] is and what app it is, and answer with
     * [TaskArrivalEvent.ForeignTask] when it sits on a streamed app display.
     */
    data class ProbeTask(val taskId: Int) : TaskArrivalAction()

    /**
     * WIN-89: move task [taskId] of [pkg] off [sourceStream]'s display onto
     * [targetStream]'s ([targetDisplayId]), the window that already shows
     * that app, and tell the Mac to raise it.
     */
    data class RedirectTask(
        val sourceStream: Int,
        val targetStream: Int,
        val targetDisplayId: Int,
        val taskId: Int,
        val pkg: String,
    ) : TaskArrivalAction()
}

internal data class TaskArrivalState(
    val phase: TaskArrivalPhase = TaskArrivalPhase.IDLE,
    val streams: Map<Int, ArrivalStream> = emptyMap(),
    /** Task ids the phone launched or moved: never reported (WIN-48). */
    val ownTasks: Set<Int> = emptySet(),
    /** Task ids already reported, or deliberately dropped by the throttle. */
    val reported: Set<Int> = emptySet(),
    val lastReportMs: Map<String, Long> = emptyMap(),
    /** Packages with a launch in flight. */
    val launchPkgs: Set<String> = emptySet(),
    /** Ids seen before their package was known (the first callback may omit it). */
    val unresolved: Map<Int, Long> = emptyMap(),
    /** Streams whose streamed task moved to the phone and await the empty check. */
    val moveChecks: Set<Int> = emptySet(),
    /**
     * WIN-89: another app's tasks already handled on a streamed display (reported,
     * redirected, dropped by the throttle, or kept because they may not leave),
     * with the time each was first handled. An entry lasts while the task stays
     * on that display.
     */
    val foreign: Map<DisplayTask, Long> = emptyMap(),
    /** WIN-89: the phone's own moves whose display change has not arrived yet. */
    val ownMoveDisplays: Set<DisplayTask> = emptySet(),
    /**
     * WIN-89: streams a redirect is filling, with the time their guard ends
     * ([Long.MAX_VALUE] while the move is in flight): their display may look
     * empty meanwhile, and that is not the app's exit.
     */
    val redirectGuards: Map<Int, Long> = emptyMap(),
    /**
     * WIN-89: fresh tasks whose package already has an open window while
     * another app's window is also open; held for one probe so a cross-app
     * arrival on the other window's display redirects instead of racing WIN-44.
     */
    val pendingSameApp: Map<Int, String> = emptyMap(),
)

internal data class TaskArrivalStep(
    val state: TaskArrivalState,
    val actions: List<TaskArrivalAction>,
)

internal object TaskArrivalMachine {

    /** The per-package report interval (WIN-44). */
    const val REPORT_INTERVAL_MS = 1_000L

    /** The phone's own display: a task moving there is the person opening it. */
    const val PHONE_DISPLAY = 0

    /** How long an id may wait for its package before the lead is dropped. */
    const val UNRESOLVED_MS = 5_000L

    /**
     * WIN-89: how long a handled foreign task must have been known before the
     * stream's own task back on top forgets it.
     */
    const val FOREIGN_SETTLE_MS = 2_000L

    /** WIN-89: how long a redirected window's empty display is not an exit after the move. */
    const val REDIRECT_GUARD_MS = 2_000L

    /**
     * WIN-89: how long a host window keeps its own title, task id and audio
     * attribution while the Mac adopts a reported foreign task. Past this
     * grace (cap, offline, or refused adopt), the window follows what it shows.
     */
    const val ADOPT_GRACE_MS = 1_500L

    /**
     * Whether [displayId] is still inside the adoption grace for [taskId].
     * True suppresses title/taskId/audio churn during a normal adopt; false
     * lets a trapped task (at the cap or refused) take over honestly.
     */
    fun holdsForeignTop(state: TaskArrivalState, displayId: Int, taskId: Int, nowMs: Long): Boolean {
        val at = state.foreign[DisplayTask(displayId, taskId)] ?: return false
        return nowMs - at < ADOPT_GRACE_MS
    }

    fun transition(state: TaskArrivalState, event: TaskArrivalEvent): TaskArrivalStep {
        if (state.phase == TaskArrivalPhase.IDLE && event !is TaskArrivalEvent.StreamOpened) {
            return TaskArrivalStep(state, emptyList())
        }
        return when (event) {
            is TaskArrivalEvent.StreamOpened -> {
                val streams = state.streams + (event.stream to
                    ArrivalStream(event.stream, event.displayId, event.pkg, event.taskId))
                val own = if (event.taskId > 0) state.ownTasks + event.taskId else state.ownTasks
                TaskArrivalStep(
                    state.copy(
                        phase = TaskArrivalPhase.WATCHING,
                        streams = streams,
                        ownTasks = own,
                        unresolved = state.unresolved - event.taskId,
                        moveChecks = state.moveChecks - event.stream,
                        foreign = state.foreign.filterKeys { it.taskId != event.taskId },
                        ownMoveDisplays = state.ownMoveDisplays.filterNot { it.displayId == event.displayId }.toSet(),
                        pendingSameApp = state.pendingSameApp - event.taskId,
                    ),
                    emptyList(),
                )
            }

            is TaskArrivalEvent.StreamResolved -> {
                val existing = state.streams[event.stream]
                    ?: return TaskArrivalStep(state, emptyList())
                if (existing.pkg.isNotEmpty() || event.pkg.isEmpty()) return TaskArrivalStep(state, emptyList())
                val taskId = if (event.taskId > 0) event.taskId else existing.taskId
                val own = if (taskId > 0) state.ownTasks + taskId else state.ownTasks
                TaskArrivalStep(
                    state.copy(
                        streams = state.streams + (event.stream to existing.copy(pkg = event.pkg, taskId = taskId)),
                        ownTasks = own,
                        unresolved = state.unresolved - taskId,
                    ),
                    emptyList(),
                )
            }

            is TaskArrivalEvent.StreamTask -> {
                val existing = state.streams[event.stream]
                    ?: return TaskArrivalStep(state, emptyList())
                if (existing.taskId == event.taskId) return TaskArrivalStep(state, emptyList())
                val own = if (event.taskId > 0) state.ownTasks + event.taskId else state.ownTasks
                TaskArrivalStep(
                    state.copy(
                        streams = state.streams + (event.stream to existing.copy(taskId = event.taskId)),
                        ownTasks = own,
                        unresolved = state.unresolved - event.taskId,
                        // A task is back on the display: the display-change
                        // probe no longer has an empty display to report.
                        moveChecks = state.moveChecks - event.stream,
                        foreign = state.foreign - DisplayTask(existing.displayId, event.taskId),
                    ),
                    emptyList(),
                )
            }

            is TaskArrivalEvent.StreamClosed -> TaskArrivalStep(closed(state, event.stream), emptyList())

            is TaskArrivalEvent.OwnLaunchStarted ->
                TaskArrivalStep(state.copy(launchPkgs = state.launchPkgs + event.pkg), emptyList())

            is TaskArrivalEvent.OwnLaunchFinished -> {
                val own = if (event.taskId > 0) state.ownTasks + event.taskId else state.ownTasks
                TaskArrivalStep(
                    state.copy(
                        launchPkgs = state.launchPkgs - event.pkg,
                        ownTasks = own,
                        unresolved = state.unresolved - event.taskId,
                        pendingSameApp = state.pendingSameApp - event.taskId,
                    ),
                    emptyList(),
                )
            }

            is TaskArrivalEvent.OwnMove -> {
                val own = if (event.taskId > 0) state.ownTasks + event.taskId else state.ownTasks
                val moves = if (event.taskId > 0 && event.displayId > PHONE_DISPLAY) {
                    state.ownMoveDisplays + DisplayTask(event.displayId, event.taskId)
                } else {
                    state.ownMoveDisplays
                }
                TaskArrivalStep(
                    state.copy(
                        ownTasks = own,
                        unresolved = state.unresolved - event.taskId,
                        ownMoveDisplays = moves,
                        pendingSameApp = state.pendingSameApp - event.taskId,
                    ),
                    emptyList(),
                )
            }

            is TaskArrivalEvent.Created -> created(state, event)

            is TaskArrivalEvent.DisplayChanged -> {
                val moved = state.streams.values.filter {
                    it.taskId > 0 && it.taskId == event.taskId && it.displayId != event.displayId
                }
                // The task left every other display: what was known about it
                // there no longer holds (WIN-89).
                var next = state.copy(
                    foreign = state.foreign.filterKeys {
                        it.taskId != event.taskId || it.displayId == event.displayId
                    },
                )
                val actions = ArrayList<TaskArrivalAction>(moved.size + 1)
                for (stream in moved) {
                    if (event.displayId != PHONE_DISPLAY) continue
                    next = next.copy(moveChecks = next.moveChecks + stream.stream)
                    actions.add(TaskArrivalAction.ProbeDisplay(stream.stream, stream.displayId))
                }
                val landing = landed(next, event.taskId, event.displayId, pkg = null, nowMs = event.nowMs)
                TaskArrivalStep(landing.state, actions + landing.actions)
            }

            is TaskArrivalEvent.MovedToFront -> landed(state, event.taskId, event.displayId, event.pkg, event.nowMs)

            is TaskArrivalEvent.ForeignTask -> foreignTask(state, event)

            is TaskArrivalEvent.TaskLocation -> taskLocation(state, event)

            is TaskArrivalEvent.StreamOnTop -> {
                // Only an entry settled for a while: a title read taken just
                // before the task arrived must not forget it (WIN-89).
                val foreign = state.foreign.filter { (key, at) ->
                    key.displayId != event.displayId || event.nowMs - at < FOREIGN_SETTLE_MS
                }
                TaskArrivalStep(state.copy(foreign = foreign), emptyList())
            }

            is TaskArrivalEvent.RedirectDone -> {
                val target = state.streams[event.targetStream]
                    ?: return TaskArrivalStep(state.copy(redirectGuards = state.redirectGuards - event.targetStream), emptyList())
                // The guard outlives the move by a moment: an exit poll that
                // read the empty display mid-move may report it just after.
                var next = state.copy(
                    redirectGuards = state.redirectGuards + (target.stream to event.nowMs + REDIRECT_GUARD_MS),
                    ownMoveDisplays = state.ownMoveDisplays - DisplayTask(target.displayId, event.taskId),
                )
                if (event.moved) {
                    next = next.copy(
                        streams = next.streams + (target.stream to target.copy(taskId = event.taskId)),
                        ownTasks = next.ownTasks + event.taskId,
                        foreign = next.foreign.filterKeys { it.taskId != event.taskId },
                        moveChecks = next.moveChecks - target.stream,
                    )
                }
                TaskArrivalStep(next, emptyList())
            }

            is TaskArrivalEvent.Removed -> {
                val stream = state.streams.values.firstOrNull { it.taskId == event.taskId }
                val next = state.copy(
                    unresolved = state.unresolved - event.taskId,
                    foreign = state.foreign.filterKeys { it.taskId != event.taskId },
                    ownMoveDisplays = state.ownMoveDisplays.filterNot { it.taskId == event.taskId }.toSet(),
                    pendingSameApp = state.pendingSameApp - event.taskId,
                )
                if (stream == null) {
                    TaskArrivalStep(next, emptyList())
                } else {
                    // The removed task may have been a share sheet on top of
                    // the app's own task (ISS-33): only an empty display is
                    // the app's exit.
                    TaskArrivalStep(
                        next,
                        listOf(TaskArrivalAction.ProbeDisplay(stream.stream, stream.displayId)),
                    )
                }
            }

            is TaskArrivalEvent.MoveCheck -> {
                if (event.stream !in state.moveChecks) return TaskArrivalStep(state, emptyList())
                val next = state.copy(moveChecks = state.moveChecks - event.stream)
                if (event.displayStillHasTask) {
                    TaskArrivalStep(next, emptyList())
                } else {
                    TaskArrivalStep(closed(next, event.stream), listOf(TaskArrivalAction.CloseMovedToPhone(event.stream)))
                }
            }

            is TaskArrivalEvent.DisplayEmpty -> {
                val stream = state.streams[event.stream] ?: return TaskArrivalStep(state, emptyList())
                val guard = state.redirectGuards[event.stream]
                if (guard != null) {
                    // A redirect is filling this display (WIN-89): empty for
                    // a moment is not the app's exit.
                    if (event.nowMs < guard) return TaskArrivalStep(state, emptyList())
                    return transition(state.copy(redirectGuards = state.redirectGuards - event.stream), event)
                }
                // The stream's task went to the phone and the display it left
                // is empty: that close is `moved_to_phone`. Otherwise the app
                // itself ended, even when its last top task was a share sheet.
                val action = if (event.stream in state.moveChecks) {
                    TaskArrivalAction.CloseMovedToPhone(stream.stream)
                } else {
                    TaskArrivalAction.CloseAppExited(stream.stream)
                }
                TaskArrivalStep(closed(state, stream.stream), listOf(action))
            }
        }
    }

    private fun created(state: TaskArrivalState, event: TaskArrivalEvent.Created): TaskArrivalStep {
        if (event.taskId in state.ownTasks) return TaskArrivalStep(state, emptyList())
        val pkg = event.pkg
        if (pkg == null) {
            // The first callback for an id may carry no component; keep it until
            // the second one names the package, but never forever.
            val stale = state.unresolved.filterValues { event.nowMs - it > UNRESOLVED_MS }.keys
            val unresolved = (state.unresolved - stale) +
                (event.taskId to (state.unresolved[event.taskId] ?: event.nowMs))
            // WIN-89: the task may be another app's, born on a streamed
            // display; the probe reads where it is and what it is.
            return TaskArrivalStep(state.copy(unresolved = unresolved), probeIfAppStreams(state, event.taskId))
        }
        var next = state.copy(unresolved = state.unresolved - event.taskId)
        if (pkg in next.launchPkgs) {
            return TaskArrivalStep(next.copy(ownTasks = next.ownTasks + event.taskId), emptyList())
        }
        val target = next.streams.values.filter { it.pkg == pkg }.minByOrNull { it.stream }
            ?: return TaskArrivalStep(next, probeIfAppStreams(next, event.taskId))
        // WIN-89: when another app's window is also open, a fresh task of
        // `pkg` may have landed on THAT window's display (cross-app arrival ->
        // redirect) rather than on display 0 as a new window of `pkg` (WIN-44).
        // Probe first so the two never race.
        val hasOtherHost = next.streams.values.any { isAppHost(it) && it.pkg != pkg }
        if (hasOtherHost && event.taskId > 0) {
            return TaskArrivalStep(
                next.copy(pendingSameApp = next.pendingSameApp + (event.taskId to pkg)),
                listOf(TaskArrivalAction.ProbeTask(event.taskId)),
            )
        }
        return reportSameApp(next, target.stream, event.taskId, pkg, event.nowMs)
    }

    private fun reportSameApp(
        state: TaskArrivalState,
        targetStream: Int,
        taskId: Int,
        pkg: String,
        nowMs: Long,
    ): TaskArrivalStep {
        if (taskId in state.reported) return TaskArrivalStep(state, emptyList())
        val last = state.lastReportMs[pkg]
        if (last != null && nowMs - last < REPORT_INTERVAL_MS) {
            // The package already reported this second: the task is seen and
            // never reported later, which keeps "once per task" true.
            return TaskArrivalStep(state.copy(reported = state.reported + taskId), emptyList())
        }
        val next = state.copy(
            reported = state.reported + taskId,
            lastReportMs = state.lastReportMs + (pkg to nowMs),
        )
        return TaskArrivalStep(next, listOf(TaskArrivalAction.Report(targetStream, taskId, pkg)))
    }

    private fun taskLocation(state: TaskArrivalState, event: TaskArrivalEvent.TaskLocation): TaskArrivalStep {
        val pendingPkg = state.pendingSameApp[event.taskId] ?: return TaskArrivalStep(state, emptyList())
        val next = state.copy(pendingSameApp = state.pendingSameApp - event.taskId)
        if (event.taskId in next.ownTasks) return TaskArrivalStep(next, emptyList())
        val host = hostOn(next, event.displayId)
        if (host != null && host.pkg != pendingPkg) {
            // Landed on another app's display: handled as ForeignTask instead.
            return TaskArrivalStep(next, emptyList())
        }
        val target = next.streams.values.filter { it.pkg == pendingPkg }.minByOrNull { it.stream }
            ?: return TaskArrivalStep(next, emptyList())
        return reportSameApp(next, target.stream, event.taskId, pendingPkg, event.nowMs)
    }

    /** WIN-89: a probe for a fresh task, when an app window could be its host. */
    private fun probeIfAppStreams(state: TaskArrivalState, taskId: Int): List<TaskArrivalAction> =
        if (taskId > 0 && state.streams.values.any { isAppHost(it) }) {
            listOf(TaskArrivalAction.ProbeTask(taskId))
        } else {
            emptyList()
        }

    /** An app stream on a display of its own: the only host of WIN-89 (never a link, never the phone). */
    private fun isAppHost(stream: ArrivalStream): Boolean = stream.pkg.isNotEmpty() && stream.displayId > PHONE_DISPLAY

    private fun hostOn(state: TaskArrivalState, displayId: Int): ArrivalStream? =
        if (displayId <= PHONE_DISPLAY) null else
            state.streams.values.filter { isAppHost(it) && it.displayId == displayId }.minByOrNull { it.stream }

    /**
     * WIN-89: a task arrived on [displayId] by a display change or by coming to
     * the front. Another open app window's own task goes straight back to that
     * window; any other foreign task is probed for its app.
     */
    private fun landed(state: TaskArrivalState, taskId: Int, displayId: Int, pkg: String?, nowMs: Long): TaskArrivalStep {
        val host = hostOn(state, displayId) ?: return TaskArrivalStep(state, emptyList())
        if (taskId <= 0 || taskId == host.taskId) return TaskArrivalStep(state, emptyList())
        val key = DisplayTask(displayId, taskId)
        if (key in state.ownMoveDisplays) {
            return TaskArrivalStep(state.copy(ownMoveDisplays = state.ownMoveDisplays - key), emptyList())
        }
        if (key in state.foreign) return TaskArrivalStep(state, emptyList())
        if (pkg != null && pkg == host.pkg) return TaskArrivalStep(state, emptyList())
        val owner = state.streams.values.firstOrNull {
            it.stream != host.stream && isAppHost(it) && it.taskId == taskId && it.pkg != host.pkg
        }
        if (owner != null) return redirect(state.copy(pendingSameApp = state.pendingSameApp - taskId), host, owner, taskId, key, nowMs)
        return TaskArrivalStep(state, listOf(TaskArrivalAction.ProbeTask(taskId)))
    }

    private fun foreignTask(state: TaskArrivalState, event: TaskArrivalEvent.ForeignTask): TaskArrivalStep {
        val host = hostOn(state, event.displayId) ?: return TaskArrivalStep(state, emptyList())
        if (event.taskId <= 0 || event.taskId == host.taskId || event.pkg.isEmpty() || event.pkg == host.pkg) {
            return TaskArrivalStep(state, emptyList())
        }
        val cleaned = state.copy(pendingSameApp = state.pendingSameApp - event.taskId)
        val key = DisplayTask(event.displayId, event.taskId)
        if (key in cleaned.foreign || key in cleaned.ownMoveDisplays) return TaskArrivalStep(cleaned, emptyList())
        // A dialog, a chooser, SystemUI, the home screen or Contigua itself
        // stays in the window that opened it, and is not asked about again
        // while it is there.
        if (!event.eligible || event.pkg in cleaned.launchPkgs) {
            return TaskArrivalStep(cleaned.copy(foreign = cleaned.foreign + (key to event.nowMs)), emptyList())
        }
        val owner = cleaned.streams.values.firstOrNull {
            it.stream != host.stream && isAppHost(it) && it.taskId == event.taskId
        } ?: cleaned.streams.values.filter {
            it.stream != host.stream && isAppHost(it) && it.pkg == event.pkg
        }.minByOrNull { it.stream }
        if (owner != null) return redirect(cleaned, host, owner, event.taskId, key, event.nowMs)
        val seen = cleaned.copy(foreign = cleaned.foreign + (key to event.nowMs))
        val last = cleaned.lastReportMs[event.pkg]
        if (last != null && event.nowMs - last < REPORT_INTERVAL_MS) {
            // The package already reported this second: this arrival stays
            // seen and is not reported while it sits on this display.
            return TaskArrivalStep(seen, emptyList())
        }
        return TaskArrivalStep(
            seen.copy(lastReportMs = seen.lastReportMs + (event.pkg to event.nowMs)),
            listOf(TaskArrivalAction.Report(host.stream, event.taskId, event.pkg)),
        )
    }

    private fun redirect(
        state: TaskArrivalState,
        host: ArrivalStream,
        owner: ArrivalStream,
        taskId: Int,
        key: DisplayTask,
        nowMs: Long,
    ): TaskArrivalStep {
        val next = state.copy(
            foreign = state.foreign + (key to nowMs),
            ownMoveDisplays = state.ownMoveDisplays + DisplayTask(owner.displayId, taskId),
            redirectGuards = state.redirectGuards + (owner.stream to Long.MAX_VALUE),
        )
        return TaskArrivalStep(
            next,
            listOf(TaskArrivalAction.RedirectTask(host.stream, owner.stream, owner.displayId, taskId, owner.pkg)),
        )
    }

    /** Forget a closed stream; the machine returns to Idle with the last one. */
    private fun closed(state: TaskArrivalState, stream: Int): TaskArrivalState {
        val gone = state.streams[stream]
        val streams = state.streams - stream
        if (streams.isEmpty()) return TaskArrivalState()
        val display = gone?.displayId
        return state.copy(
            streams = streams,
            moveChecks = state.moveChecks - stream,
            redirectGuards = state.redirectGuards - stream,
            foreign = if (display == null) state.foreign else state.foreign.filterKeys { it.displayId != display },
            ownMoveDisplays = if (display == null) state.ownMoveDisplays else
                state.ownMoveDisplays.filterNot { it.displayId == display }.toSet(),
        )
    }
}

/**
 * The synchronized face of [TaskArrivalMachine]: one event in, its actions out.
 * The log line is ids and event names only — a label is never printed.
 */
internal class TaskArrival(private val log: (String) -> Unit = {}) {

    @Volatile private var state = TaskArrivalState()

    val phase: TaskArrivalPhase get() = state.phase

    fun streamTask(stream: Int): Int? = state.streams[stream]?.taskId

    fun holdsForeignTop(displayId: Int, taskId: Int, nowMs: Long): Boolean =
        TaskArrivalMachine.holdsForeignTop(state, displayId, taskId, nowMs)

    /** The machine's whole state, for a test's look at its facts. */
    internal val snapshot: TaskArrivalState get() = state

    @Synchronized
    fun on(event: TaskArrivalEvent): List<TaskArrivalAction> {
        val before = state.phase
        val step = TaskArrivalMachine.transition(state, event)
        state = step.state
        if (before != state.phase) {
            log("task arrival: $before --${eventName(event)}--> ${state.phase}")
        } else if (step.actions.isNotEmpty()) {
            log("task arrival: ${eventName(event)} -> ${step.actions.joinToString { actionName(it) }}")
        }
        return step.actions
    }

    private fun eventName(event: TaskArrivalEvent): String = when (event) {
        is TaskArrivalEvent.StreamOpened -> "stream.open ${event.stream}"
        is TaskArrivalEvent.StreamTask -> "stream.task ${event.stream}"
        is TaskArrivalEvent.StreamResolved -> "stream.resolved ${event.stream}"
        is TaskArrivalEvent.StreamClosed -> "stream.closed ${event.stream}"
        is TaskArrivalEvent.OwnLaunchStarted -> "own.launch"
        is TaskArrivalEvent.OwnLaunchFinished -> "own.launched task=${event.taskId}"
        is TaskArrivalEvent.OwnMove -> "own.move task=${event.taskId} display=${event.displayId}"
        is TaskArrivalEvent.Created -> "created task=${event.taskId}"
        is TaskArrivalEvent.DisplayChanged -> "display task=${event.taskId} display=${event.displayId}"
        is TaskArrivalEvent.MovedToFront -> "front task=${event.taskId} display=${event.displayId}"
        is TaskArrivalEvent.ForeignTask ->
            "foreign task=${event.taskId} display=${event.displayId} eligible=${event.eligible}"
        is TaskArrivalEvent.TaskLocation -> "location task=${event.taskId} display=${event.displayId}"
        is TaskArrivalEvent.StreamOnTop -> "stream.top display=${event.displayId}"
        is TaskArrivalEvent.RedirectDone ->
            "redirect.done stream=${event.targetStream} task=${event.taskId} moved=${event.moved}"
        is TaskArrivalEvent.Removed -> "removed task=${event.taskId}"
        is TaskArrivalEvent.MoveCheck -> "move.check stream=${event.stream} hasTask=${event.displayStillHasTask}"
        is TaskArrivalEvent.DisplayEmpty -> "display.empty stream=${event.stream}"
    }

    private fun actionName(action: TaskArrivalAction): String = when (action) {
        is TaskArrivalAction.Report -> "report stream=${action.stream} task=${action.taskId}"
        is TaskArrivalAction.CloseMovedToPhone -> "close.moved_to_phone stream=${action.stream}"
        is TaskArrivalAction.CloseAppExited -> "close.app_exited stream=${action.stream}"
        is TaskArrivalAction.ProbeDisplay -> "probe stream=${action.stream} display=${action.displayId}"
        is TaskArrivalAction.ProbeTask -> "probe task=${action.taskId}"
        is TaskArrivalAction.RedirectTask ->
            "redirect task=${action.taskId} stream=${action.sourceStream} -> ${action.targetStream}"
    }
}
