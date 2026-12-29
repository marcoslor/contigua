package app.contigua.ui.theme

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.os.VibrationAttributes
import android.os.VibrationEffect
import android.os.VibrationEffect.Composition.PRIMITIVE_CLICK
import android.os.VibrationEffect.Composition.PRIMITIVE_LOW_TICK
import android.os.VibrationEffect.Composition.PRIMITIVE_QUICK_FALL
import android.os.VibrationEffect.Composition.PRIMITIVE_QUICK_RISE
import android.os.VibrationEffect.Composition.PRIMITIVE_SPIN
import android.os.VibrationEffect.Composition.PRIMITIVE_THUD
import android.os.VibrationEffect.Composition.PRIMITIVE_TICK
import android.os.VibratorManager
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.waitForUpOrCancellation
import androidx.compose.runtime.Composable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput

/** One thing the motor does, [wait] milliseconds after it has done the one before. */
data class Beat(val primitive: Int, val strength: Float, val wait: Int = 0)

/** What becomes of a [Feel] while an earlier one still has the motor. */
enum class Manner { CUTS_IN, WAITS, GIVES_WAY }

/**
 * Everything the app can be felt doing (PHONE-34, docs/DESIGN.md §2 Haptics).
 * Each has the motor to itself for [holds] milliseconds: a vibration that comes
 * too soon cuts the last one off, and a click cut off is no click. Two clicks
 * with nothing between them are one that hits harder than the motor's hardest.
 * [plain] is for a phone whose motor cannot play the [beats].
 */
enum class Feel(val manner: Manner, val holds: Long, val plain: Int, vararg val beats: Beat) {
    /** A finger lands on something that gives; [RELEASE] is the other half of the click. */
    PRESS(
        Manner.CUTS_IN, 55, VibrationEffect.EFFECT_HEAVY_CLICK,
        Beat(PRIMITIVE_CLICK, 1f), Beat(PRIMITIVE_CLICK, 0.8f),
    ),
    RELEASE(Manner.WAITS, 30, VibrationEffect.EFFECT_TICK, Beat(PRIMITIVE_CLICK, 0.75f)),
    ON(
        Manner.WAITS, 130, VibrationEffect.EFFECT_DOUBLE_CLICK,
        Beat(PRIMITIVE_TICK, 1f), Beat(PRIMITIVE_CLICK, 1f, 40), Beat(PRIMITIVE_CLICK, 0.8f),
    ),
    OFF(
        Manner.WAITS, 90, VibrationEffect.EFFECT_CLICK,
        Beat(PRIMITIVE_CLICK, 1f), Beat(PRIMITIVE_LOW_TICK, 1f, 30),
    ),

    /** Past here, letting go does it. */
    THRESHOLD(
        Manner.CUTS_IN, 55, VibrationEffect.EFFECT_HEAVY_CLICK,
        Beat(PRIMITIVE_CLICK, 1f), Beat(PRIMITIVE_CLICK, 0.8f),
    ),
    DONE(
        Manner.WAITS, 160, VibrationEffect.EFFECT_DOUBLE_CLICK,
        Beat(PRIMITIVE_CLICK, 0.8f), Beat(PRIMITIVE_CLICK, 1f, 60), Beat(PRIMITIVE_CLICK, 1f),
    ),

    /** What is dragged runs over a fine rib. */
    RIB(Manner.GIVES_WAY, 14, VibrationEffect.EFFECT_TICK, Beat(PRIMITIVE_TICK, 1f)),
    BUMP(Manner.GIVES_WAY, 30, VibrationEffect.EFFECT_TICK, Beat(PRIMITIVE_CLICK, 1f)),
    WOBBLE(Manner.GIVES_WAY, 24, VibrationEffect.EFFECT_TICK, Beat(PRIMITIVE_LOW_TICK, 1f)),

    /** The O out of the C, and back in: the best click there is, the weight behind it, and its echo. */
    FREED(
        Manner.CUTS_IN, 140, VibrationEffect.EFFECT_HEAVY_CLICK,
        Beat(PRIMITIVE_CLICK, 1f), Beat(PRIMITIVE_CLICK, 1f), Beat(PRIMITIVE_QUICK_FALL, 1f),
    ),
    SNAP(
        Manner.CUTS_IN, 480, VibrationEffect.EFFECT_HEAVY_CLICK,
        Beat(PRIMITIVE_CLICK, 1f), Beat(PRIMITIVE_CLICK, 1f), Beat(PRIMITIVE_THUD, 1f),
        Beat(PRIMITIVE_QUICK_FALL, 0.6f), Beat(PRIMITIVE_LOW_TICK, 0.4f, 40), Beat(PRIMITIVE_LOW_TICK, 0.2f, 70),
    ),

    // The first run's film, as it plays (PHONE-35).
    FALLS(Manner.CUTS_IN, 0, VibrationEffect.EFFECT_TICK, Beat(PRIMITIVE_QUICK_RISE, 1f, 50)),
    LANDS(
        Manner.CUTS_IN, 0, VibrationEffect.EFFECT_HEAVY_CLICK,
        Beat(PRIMITIVE_CLICK, 1f), Beat(PRIMITIVE_CLICK, 1f), Beat(PRIMITIVE_THUD, 1f),
    ),
    POPS(
        Manner.CUTS_IN, 0, VibrationEffect.EFFECT_CLICK,
        Beat(PRIMITIVE_CLICK, 1f), Beat(PRIMITIVE_SPIN, 1f), Beat(PRIMITIVE_LOW_TICK, 0.8f, 20),
    ),

    /** The C is drawn like a zip closing, up to the click. */
    DRAWS(
        Manner.CUTS_IN, 0, VibrationEffect.EFFECT_TICK,
        *Array(10) { Beat(PRIMITIVE_TICK, 0.46f + 0.06f * it, 34 - 2 * it) },
    ),

    /**
     * The O drops in and the stickers fly out: a blast, then the room it went
     * off in. Each echo is about half the one before, and further from it.
     */
    JOINS(
        Manner.CUTS_IN, 1_000, VibrationEffect.EFFECT_HEAVY_CLICK,
        Beat(PRIMITIVE_CLICK, 1f), Beat(PRIMITIVE_CLICK, 1f), Beat(PRIMITIVE_CLICK, 1f),
        Beat(PRIMITIVE_THUD, 1f), Beat(PRIMITIVE_QUICK_FALL, 0.9f),
        Beat(PRIMITIVE_THUD, 0.55f), Beat(PRIMITIVE_QUICK_FALL, 0.45f),
        Beat(PRIMITIVE_LOW_TICK, 0.4f, 40), Beat(PRIMITIVE_LOW_TICK, 0.25f, 70), Beat(PRIMITIVE_LOW_TICK, 0.12f, 100),
    ),

    /** They go back into the O, faster and faster. */
    SWALLOWS(
        Manner.WAITS, 300, VibrationEffect.EFFECT_CLICK,
        *Array(6) { Beat(PRIMITIVE_TICK, 0.65f + 0.07f * it, 20 - 4 * it) }, Beat(PRIMITIVE_QUICK_RISE, 1f),
    ),
    OPENS(
        Manner.GIVES_WAY, 180, VibrationEffect.EFFECT_TICK,
        Beat(PRIMITIVE_QUICK_RISE, 0.8f), Beat(PRIMITIVE_CLICK, 0.9f),
    ),
}

/** What the app lets a hand feel. The default feels nothing, for previews and tests. */
fun interface Hand {
    /** [strength], 0 to 1, is for what can happen harder or softer. */
    fun feels(feel: Feel, strength: Float)
}

fun Hand.feels(feel: Feel) = feels(feel, 1f)

val LocalHand = staticCompositionLocalOf { Hand { _, _ -> } }

/** Whose turn on the motor it is, in milliseconds. */
class Turns {
    private var free = 0L

    /** How long [feel] waits, asked for at [now]; null when it is dropped. */
    fun wait(feel: Feel, now: Long): Long? {
        val wait = when (feel.manner) {
            Manner.CUTS_IN -> 0L
            Manner.WAITS -> (free - now).coerceAtLeast(0)
            Manner.GIVES_WAY -> if (free > now) return null else 0L
        }
        // Late, it would belong to nothing the finger did.
        if (wait > TOO_LATE) return null
        free = now + wait + feel.holds
        return wait
    }

    private companion object {
        const val TOO_LATE = 120L
    }
}

/**
 * The phone's motor, as touch feedback: how strong it is, and whether it moves
 * at all, stay the phone's own settings. Only ever used from the main thread.
 */
class Motor(context: Context) : Hand {
    private val vibrator = context.getSystemService(VibratorManager::class.java)?.defaultVibrator
    private val touch = VibrationAttributes.createForUsage(VibrationAttributes.USAGE_TOUCH)
    private val later = Handler(Looper.getMainLooper())
    private val turns = Turns()
    private val able = Feel.entries.filterTo(mutableSetOf()) { feel ->
        vibrator?.areAllPrimitivesSupported(*feel.beats.map { it.primitive }.toIntArray()) == true
    }

    override fun feels(feel: Feel, strength: Float) {
        if (vibrator?.hasVibrator() != true) return
        val wait = turns.wait(feel, SystemClock.uptimeMillis()) ?: return
        if (feel.manner == Manner.CUTS_IN) later.removeCallbacksAndMessages(null)
        if (wait == 0L) play(feel, strength) else later.postDelayed({ play(feel, strength) }, wait)
    }

    private fun play(feel: Feel, strength: Float) {
        val effect = if (feel in able) {
            VibrationEffect.startComposition().apply {
                for (beat in feel.beats) addPrimitive(beat.primitive, (beat.strength * strength).coerceIn(0f, 1f), beat.wait)
            }.compose()
        } else {
            VibrationEffect.createPredefined(feel.plain)
        }
        vibrator?.vibrate(effect, touch)
    }
}

/** Says when something has been dragged another [every] of its units. */
class Ribs(private val every: Float) {
    private var since = 0f

    fun passes(by: Float): Boolean {
        since += by
        if (since < every) return false
        since = 0f
        return true
    }
}

/**
 * Clicks in as a finger lands and out as it lifts, like a real button. It does
 * not wait to see whether the finger scrolls: a click that comes late is not
 * the finger's. [out] is false for what answers the lifting itself.
 */
@Composable
fun Modifier.clicks(enabled: Boolean = true, out: Boolean = true): Modifier {
    val hand = LocalHand.current
    if (!enabled) return this
    return pointerInput(hand, out) {
        awaitEachGesture {
            awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            hand.feels(Feel.PRESS)
            if (waitForUpOrCancellation(PointerEventPass.Initial) != null && out) hand.feels(Feel.RELEASE)
        }
    }
}
