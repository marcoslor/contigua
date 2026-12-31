package app.contigua.ui

import app.contigua.proto.Json
import app.contigua.ui.theme.CoShape
import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

/** [PAIR-4] a code's digits move here as on the Mac and the page: all three are held to protocol/vectors/pairing_code.json. */
class PairingMovesTest {
    private val root = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "protocol/vectors").isDirectory }
    private val all = Json.parseObject(File(root, "protocol/vectors/pairing_code.json").readText())

    private fun number(value: Any?) = (value as Number).toFloat()
    private fun numbers(value: Any?) = (value as List<*>).map(::number)

    @Test
    fun `the shapes, the times and the moves are the shared ones`() {
        assertEquals(all["shapes"], ('0'..'9').map { CoShape.of(it).name.lowercase() })
        assertEquals(
            listOf("arriveStepMs", "arriveScale", "firstMs", "stepMs", "moveMs", "cycleMs").map { number(all[it]) },
            listOf(
                PairingMoves.ARRIVE_STEP_MS, PairingMoves.ARRIVE_SCALE, PairingMoves.FIRST_MS,
                PairingMoves.STEP_MS, PairingMoves.MOVE_MS, PairingMoves.CYCLE_MS,
            ).map(::number),
        )
        assertEquals(
            (all["moves"] as Map<*, *>).mapValues { (_, keys) -> (keys as List<*>).map(::numbers) },
            PairingMoves.moves.entries.associate { (shape, keys) ->
                shape.name.lowercase() to keys.map { listOf(it.at, it.x, it.y, it.scaleX, it.scaleY, it.turn) }
            },
        )
    }

    @Test
    fun `a digit stands where the shared samples say`() {
        for (sample in all["samples"] as List<*>) {
            sample as Map<*, *>
            val pose = PairingMoves.pose(CoShape.of((sample["digit"] as String).single()), number(sample["index"]).toInt(), number(sample["ms"]))
            numbers(sample["pose"]).zip(listOf(pose.x, pose.y, pose.scaleX, pose.scaleY, pose.turn)).forEach { (want, got) ->
                assertEquals("$sample", want, got, if (want > 2 || want < -2) 0.1f else 0.002f)
            }
        }
    }
}
