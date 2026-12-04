package app.contigua.server

/**
 * `task.release` — "Continue on Phone" (WIN-83, docs/PROTOCOL.md "Continue on
 * Phone"): the inverse of `task.continue`. The Mac asks the phone to move one
 * app or link stream's task back onto the phone's own display 0.
 *
 * The rule is pure; the session performs it. A release first needs a stream
 * the phone knows (else `no_stream`, as for every stream request), then an app
 * or link stream with a task the phone can name and a task mover (else
 * `cannot_return`). The move is `TaskMove.move(taskId, 0)`, verified against
 * the task list; a verified move closes the stream with the WIN-49 reason
 * `moved_to_phone`, and anything else answers `cannot_return` and leaves the
 * stream exactly as it was.
 *
 * Nothing here wakes the phone, unlocks it, presses a key or touches a
 * setting: a locked phone keeps its keyguard and the task waits behind it.
 */
object TaskRelease {

    /** The phone's own screen: where a released task goes. */
    const val PHONE_DISPLAY = 0

    /** The `window.closed` reason a released stream ends with (WIN-49). */
    const val MOVED_TO_PHONE = "moved_to_phone"

    /** The refusal code for a known stream whose task could not go back. */
    const val CANNOT_RETURN = "cannot_return"

    /** The refusal code for a stream the phone does not know. */
    const val NO_STREAM = "no_stream"

    /** Why a release was refused, as a closed log token (never content). */
    enum class Refusal(val token: String) {
        /** The phone has no such stream: never opened, or already closed. */
        UNKNOWN_STREAM("unknown_stream"),
        /** The Phone Mirror shows display 0 already and has no task. */
        MIRROR("mirror"),
        /** A stream that has not named its content yet. */
        NO_CONTENT("no_content"),
        /** The stream's task id is not known (the phone could not read it). */
        NO_TASK("no_task"),
        /** This phone has no task mover (no task manager access). */
        NO_MOVER("no_mover"),
        /** The system refused the move, or the task did not land on display 0. */
        REFUSED("refused"),
    }

    /** What the phone knows about the stream when the request arrives. */
    data class Facts(
        val streamKnown: Boolean,
        val content: WindowContent?,
        val taskId: Int,
        val canMove: Boolean,
    )

    /** A refusal: answer `error` [code]; the stream stays exactly as it was. */
    data class Refuse(val code: String, val why: Refusal)

    /** The first step's answer: refuse at once, or move the stream's task. */
    sealed class Plan {
        /** Move [taskId] to [PHONE_DISPLAY], then ask [afterMove]. */
        data class Move(val taskId: Int) : Plan()
        data class Refused(val refusal: Refuse) : Plan()
    }

    /** The second step's answer, from the verified move. */
    sealed class Outcome {
        /** The task is on the phone: close the stream with [reason]. */
        data class Close(val reason: String) : Outcome()
        data class Refused(val refusal: Refuse) : Outcome()
    }

    /** The first step: refuse, or move the stream's task. */
    fun plan(facts: Facts): Plan {
        val why = when {
            !facts.streamKnown -> return Plan.Refused(Refuse(NO_STREAM, Refusal.UNKNOWN_STREAM))
            facts.content == WindowContent.Phone -> Refusal.MIRROR
            facts.content == null -> Refusal.NO_CONTENT
            facts.taskId <= 0 -> Refusal.NO_TASK
            !facts.canMove -> Refusal.NO_MOVER
            else -> return Plan.Move(facts.taskId)
        }
        return Plan.Refused(Refuse(CANNOT_RETURN, why))
    }

    /** The second step: [moved] is the verified answer of `TaskMove.move`. */
    fun afterMove(moved: Boolean): Outcome =
        if (moved) Outcome.Close(MOVED_TO_PHONE) else Outcome.Refused(Refuse(CANNOT_RETURN, Refusal.REFUSED))
}
