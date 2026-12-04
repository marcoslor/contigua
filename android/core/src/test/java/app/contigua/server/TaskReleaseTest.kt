package app.contigua.server

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * WIN-83: the pure `task.release` rule. Every refusal names its code and its
 * closed token; only an app or link stream with a known task and a mover is
 * moved, and only a verified move closes the stream as `moved_to_phone`.
 */
class TaskReleaseTest {

    private val app = WindowContent.App("com.example.reader", null)

    private fun facts(
        streamKnown: Boolean = true,
        content: WindowContent? = app,
        taskId: Int = 42,
        canMove: Boolean = true,
    ) = TaskRelease.Facts(streamKnown, content, taskId, canMove)

    private fun refused(code: String, why: TaskRelease.Refusal) =
        TaskRelease.Plan.Refused(TaskRelease.Refuse(code, why))

    @Test
    fun `WIN-83 an app stream with a known task is moved to display 0`() {
        assertEquals(TaskRelease.Plan.Move(42), TaskRelease.plan(facts()))
    }

    @Test
    fun `WIN-83 a link stream with a known task is moved too`() {
        val plan = TaskRelease.plan(facts(content = WindowContent.Link("https://example.org")))
        assertEquals(TaskRelease.Plan.Move(42), plan)
    }

    @Test
    fun `WIN-83 an unknown stream answers no_stream`() {
        assertEquals(
            refused(TaskRelease.NO_STREAM, TaskRelease.Refusal.UNKNOWN_STREAM),
            TaskRelease.plan(facts(streamKnown = false, content = null, taskId = 0)),
        )
    }

    @Test
    fun `WIN-83 the Phone Mirror answers cannot_return`() {
        assertEquals(
            refused(TaskRelease.CANNOT_RETURN, TaskRelease.Refusal.MIRROR),
            TaskRelease.plan(facts(content = WindowContent.Phone, taskId = 0)),
        )
    }

    @Test
    fun `WIN-83 a stream with no content yet answers cannot_return`() {
        assertEquals(
            refused(TaskRelease.CANNOT_RETURN, TaskRelease.Refusal.NO_CONTENT),
            TaskRelease.plan(facts(content = null)),
        )
    }

    @Test
    fun `WIN-83 a stream whose task id is unknown answers cannot_return`() {
        assertEquals(
            refused(TaskRelease.CANNOT_RETURN, TaskRelease.Refusal.NO_TASK),
            TaskRelease.plan(facts(taskId = 0)),
        )
    }

    @Test
    fun `WIN-83 a phone without a task mover answers cannot_return`() {
        assertEquals(
            refused(TaskRelease.CANNOT_RETURN, TaskRelease.Refusal.NO_MOVER),
            TaskRelease.plan(facts(canMove = false)),
        )
    }

    @Test
    fun `WIN-83 a verified move closes the stream as moved_to_phone`() {
        assertEquals(TaskRelease.Outcome.Close("moved_to_phone"), TaskRelease.afterMove(true))
    }

    @Test
    fun `WIN-83 a refused or unverified move answers cannot_return`() {
        assertEquals(
            TaskRelease.Outcome.Refused(TaskRelease.Refuse("cannot_return", TaskRelease.Refusal.REFUSED)),
            TaskRelease.afterMove(false),
        )
    }

    @Test
    fun `WIN-83 the refusal tokens are a closed set of plain words`() {
        val tokens = TaskRelease.Refusal.entries.map { it.token }
        assertEquals(
            listOf("unknown_stream", "mirror", "no_content", "no_task", "no_mover", "refused"),
            tokens,
        )
    }
}
