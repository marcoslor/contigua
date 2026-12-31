package app.contigua.ui

import androidx.compose.animation.core.CubicBezierEasing
import app.contigua.ui.theme.CoShape

/** Where a digit's tile stands: moved by parts of its side, scaled, and its shape (never the digit) turned by degrees. */
data class PairingPose(
    val x: Float = 0f,
    val y: Float = 0f,
    val scaleX: Float = 1f,
    val scaleY: Float = 1f,
    val turn: Float = 0f,
)

/**
 * PAIR-4: the digits of a pairing code move one after the other, each in the
 * way of its shape, then all stand still. The numbers are the Mac's
 * (`PairingMoves.swift`) and the page's (`shapes.ts`); the tests of all three
 * hold them to `protocol/vectors/pairing_code.json`.
 */
object PairingMoves {
    const val ARRIVE_STEP_MS = 60L
    const val ARRIVE_SCALE = 0.4f
    const val FIRST_MS = 900
    const val STEP_MS = 120
    const val MOVE_MS = 900
    const val CYCLE_MS = 3_600

    data class Key(val at: Float, val x: Float, val y: Float, val scaleX: Float, val scaleY: Float, val turn: Float)

    private val rest = PairingPose()
    private val ease = CubicBezierEasing(0.42f, 0f, 0.58f, 1f)

    val moves: Map<CoShape, List<Key>> = mapOf(
        CoShape.CIRCLE to listOf(
            Key(0f, 0f, 0f, 1f, 1f, 0f),
            Key(0.18f, 0f, 0.07f, 1.12f, 0.86f, 0f),
            Key(0.45f, 0f, -0.26f, 0.94f, 1.08f, 0f),
            Key(0.7f, 0f, 0.06f, 1.1f, 0.88f, 0f),
            Key(0.85f, 0f, -0.05f, 0.98f, 1.03f, 0f),
            Key(1f, 0f, 0f, 1f, 1f, 0f),
        ),
        CoShape.COOKIE to listOf(
            Key(0f, 0f, 0f, 1f, 1f, 0f),
            Key(0.25f, -0.08f, 0f, 1f, 1f, -40f),
            Key(0.7f, 0.06f, 0f, 1f, 1f, 140f),
            Key(1f, 0f, 0f, 1f, 1f, 120f),
        ),
        CoShape.CLOVER to listOf(
            Key(0f, 0f, 0f, 1f, 1f, 0f),
            Key(0.2f, 0f, 0f, 0.92f, 0.92f, -20f),
            Key(0.7f, 0f, 0f, 1.06f, 1.06f, 205f),
            Key(1f, 0f, 0f, 1f, 1f, 180f),
        ),
        CoShape.BURST to listOf(
            Key(0f, 0f, 0f, 1f, 1f, 0f),
            Key(0.25f, 0f, 0f, 0.82f, 0.82f, -12f),
            Key(0.5f, 0f, 0f, 1.16f, 1.16f, 44f),
            Key(0.75f, 0f, 0f, 0.97f, 0.97f, 34f),
            Key(1f, 0f, 0f, 1f, 1f, 36f),
        ),
        CoShape.FLOWER to listOf(
            Key(0f, 0f, 0f, 1f, 1f, 0f),
            Key(0.2f, -0.06f, 0f, 1f, 1f, -24f),
            Key(0.45f, 0.06f, 0f, 1f, 1f, 22f),
            Key(0.7f, -0.03f, 0f, 1f, 1f, -10f),
            Key(1f, 0f, 0f, 1f, 1f, 0f),
        ),
        CoShape.PUFF to listOf(
            Key(0f, 0f, 0f, 1f, 1f, 0f),
            Key(0.2f, 0f, 0f, 1.14f, 0.86f, 0f),
            Key(0.42f, 0f, 0f, 0.9f, 1.12f, 0f),
            Key(0.64f, 0f, 0f, 1.06f, 0.95f, 0f),
            Key(0.82f, 0f, 0f, 0.98f, 1.02f, 0f),
            Key(1f, 0f, 0f, 1f, 1f, 0f),
        ),
    )

    /** The pose of the digit in [shape] at place [index], [ms] after the code appeared. */
    fun pose(shape: CoShape, index: Int, ms: Float): PairingPose {
        val at = (ms.mod(CYCLE_MS.toFloat()) - FIRST_MS - index * STEP_MS) / MOVE_MS
        if (at <= 0f || at >= 1f) return rest
        val keys = moves.getValue(shape)
        val next = keys.indexOfFirst { at <= it.at }
        val from = keys[next - 1]
        val to = keys[next]
        val part = ease.transform((at - from.at) / (to.at - from.at))
        fun between(a: Float, b: Float) = a + (b - a) * part
        return PairingPose(
            between(from.x, to.x), between(from.y, to.y),
            between(from.scaleX, to.scaleX), between(from.scaleY, to.scaleY), between(from.turn, to.turn),
        )
    }
}
