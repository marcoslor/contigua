package app.contigua.ui

import androidx.annotation.StringRes
import androidx.compose.ui.geometry.Offset
import app.contigua.R
import app.contigua.ui.theme.CoLook
import app.contigua.ui.theme.CoShape
import app.contigua.ui.theme.Feel
import app.contigua.ui.theme.Ribs
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.min
import kotlin.math.sin

/** The film's own units: a phone is this wide in them, and never shorter than the other. */
internal const val FILM_WIDTH = 390f
internal const val FILM_LEAST_HEIGHT = 844f

/** Where the opening's last frame has everything, on a screen [width] by [height] film units. */
internal data class OpeningPlan(val width: Float, val height: Float) {
    /** The phone-wide column everything stands in, in the middle of a wider screen. */
    val left = (width - FILM_WIDTH) / 2

    /** A taller screen has the mark and the stickers lower, not further apart. */
    val top = ((height - FILM_LEAST_HEIGHT) * 0.4f).coerceAtLeast(0f)
    val mark = Offset(left + 27f, top + 180f)
    val o = mark + Offset(58f, 35f) * MARK_UNIT
    val c = mark + Offset(25f, 28.5f) * MARK_UNIT

    companion object {
        /** Film units to one of the mark's own. */
        const val MARK_UNIT = 4.1f
    }
}

/** What Contigua carries, each a sticker with its place on the last frame, in film units. */
internal enum class Carries(
    @param:StringRes val word: Int,
    val x: Float,
    val y: Float,
    val radius: Float,
    val shape: CoShape,
    val look: CoLook,
) {
    APPS(R.string.setup_carries_apps, 64f, 92f, 35f, CoShape.COOKIE, CoLook.NEEDS_YOU),
    NOTIFICATIONS(R.string.setup_carries_notifications, 176f, 64f, 29f, CoShape.CLOVER, CoLook.LOOKING),
    PHOTOS(R.string.setup_carries_photos, 322f, 104f, 38f, CoShape.PUFF, CoLook.PAUSED),
    CLIPBOARD(R.string.setup_carries_clipboard, 62f, 478f, 31f, CoShape.FLOWER, CoLook.LOOKING),
    FILES(R.string.setup_carries_files, 156f, 496f, 30f, CoShape.BURST, CoLook.PAUSED),
    MUSIC(R.string.setup_carries_music, 250f, 474f, 31f, CoShape.COOKIE, CoLook.NEEDS_YOU),
    HOTSPOT(R.string.setup_carries_hotspot, 340f, 490f, 31f, CoShape.CLOVER, CoLook.LOOKING),
    PAGES(R.string.setup_carries_pages, 250f, 140f, 24f, CoShape.PUFF, CoLook.NEEDS_YOU),
}

/** One sticker, wherever it has got to. Speeds are film units, or radians, a second. */
internal class Sticker(val carries: Carries, start: Offset) {
    var at = start
    var speed = Offset.Zero
    var turn = 0f
    var turning = idleTurn

    /** 0 at rest, 1 under a finger, past both as it springs. */
    var press = 0f
    var pressing = 0f

    /** Where it was a step ago, and for how many seconds that has been nearly the same place. */
    var was = start
    var stuck = 0f

    /** Stuck for long enough: it goes home over whatever is in the way. */
    var ghost = false

    /** Neighbours turn opposite ways. */
    val idleTurn get() = if (carries.ordinal % 2 == 0) -IDLE_TURN else IDLE_TURN

    private companion object {
        const val IDLE_TURN = 0.35f
    }
}

/**
 * The opening's last frame as things to play with (PHONE-35): stickers that can
 * be thrown and bump each other, an O that pulls out of the C and goes back in
 * with a click, and a C that gives. It only knows film units, seconds and one
 * finger; [Film] draws it. [calm] is for a phone whose animations are off:
 * things follow the finger and go home, and nothing moves by itself.
 */
internal class Toys(private val plan: OpeningPlan, private val calm: Boolean = false) {
    /** What the hand should feel, and how hard, 0 to 1. */
    data class Felt(val feel: Feel, val strength: Float = 1f)

    private sealed interface Held {
        data class ASticker(val sticker: Sticker, val grip: Offset) : Held
        data class TheO(val grip: Offset) : Held
        data class TheC(val from: Offset) : Held
    }

    /** Seconds since the O dropped in; below zero before. */
    var age = -1f
        private set

    /** The one touched last is on top, so it is last. */
    val stickers = Carries.entries.map { Sticker(it, plan.o) }.toMutableList()

    /** How far the O is out of the C, and how squeezed. */
    var o = Offset.Zero
        private set
    var squeeze = 0f
        private set

    /** How far the whole mark has moved. */
    var mark = Offset.Zero
        private set

    /** The age of each ring going out from the O. */
    var rings = emptyList<Float>()
        private set

    private var oSpeed = Offset.Zero
    private var squeezing = 0f
    private var oIsOut = false
    private var markSpeed = Offset.Zero
    private var held: Held? = null
    private var finger = Offset.Zero
    private var touched = false
    private var outward = false
    private val ribs = Ribs(11f)
    private val strain = Ribs(5f)
    private val felt = mutableListOf<Felt>()

    val isHeld get() = held != null

    /** Whether a frame from now would look different, on a phone where nothing moves by itself. */
    val busy get() = isHeld || oSpeed.getDistance() > 1 || stickers.any { it.speed.getDistance() > 1 || it.press > 0.01f }

    /** The O has just dropped in: a ring, and the stickers burst out of it. */
    fun burst() {
        if (age >= 0) return
        age = 0f
        rings = rings + 0f
        squeezing = SQUEEZE_KICK
        markSpeed = Offset(-83f, 30f)
    }

    /** All at home, for a screen that comes back. */
    fun settle() {
        age = maxOf(age, LOOSE + 1)
        stickers.forEach {
            it.at = home(it)
            it.speed = Offset.Zero
        }
    }

    /** A finger comes down at [at]; true when it holds something. */
    fun down(at: Offset): Boolean {
        finger = at
        if (age < TOUCHABLE) return false
        val sticker = stickers.lastOrNull { (at - it.at).getDistance() < maxOf(it.carries.radius, 26f) + 4 }
        val drop = at - plan.o - mark
        val corner = at - plan.mark
        held = when {
            sticker != null -> {
                sticker.pressing += 9f
                sticker.ghost = false
                stickers.remove(sticker)
                stickers.add(sticker)
                Held.ASticker(sticker, at - sticker.at)
            }
            drop.getDistance() < O_RADIUS + 6 -> Held.TheO(drop - o)
            corner.x in -6f..62 * OpeningPlan.MARK_UNIT && corner.y in -6f..60 * OpeningPlan.MARK_UNIT -> {
                markSpeed += Offset(30f, 60f)
                Held.TheC(at)
            }
            else -> null
        }
        touched = touched || isHeld
        return isHeld
    }

    fun move(to: Offset) {
        finger = to
    }

    fun up() {
        val sticker = (held as? Held.ASticker)?.sticker
        if (sticker != null) {
            val fast = sticker.speed.getDistance()
            if (fast > FASTEST_THROW) sticker.speed *= FASTEST_THROW / fast
        }
        held = null
    }

    /** Moves everything on by [seconds]; what the hand should feel of it, the weightiest first. */
    fun step(seconds: Float): List<Felt> {
        if (age < 0 || seconds <= 0) return emptyList()
        felt.clear()
        val steps = ceil(seconds / LONGEST_STEP).toInt()
        repeat(steps) { tick(seconds / steps) }
        return felt.sortedByDescending { it.feel.holds }
    }

    private fun tick(h: Float) {
        age += h
        rings = rings.map { it + h }.filter { it < RING_LASTS }
        moveO(h)
        moveMark(h)
        stickers.forEach { move(it, h) }
        if (age <= LOOSE) return
        for (i in stickers.indices) for (j in i + 1 until stickers.size) bump(stickers[i], stickers[j])
        for (sticker in stickers) {
            bump(sticker, plan.o + mark + o, O_RADIUS, oSpeed)
            bump(sticker, plan.c + mark, C_RADIUS, markSpeed)
        }
    }

    /** After the finger, or home on a stiff spring, and it clicks when it gets there. */
    private fun moveO(h: Float) {
        val by = held as? Held.TheO
        if (by != null) {
            val before = o
            o += (finger - by.grip - plan.o - mark - o) * (1 - exp(-40 * h))
            oSpeed = (o - before) / h
            if (!oIsOut && o.getDistance() > O_COMES_OUT) {
                oIsOut = true
                feel(Feel.FREED)
            } else if (strain.passes((o - before).getDistance())) {
                // Held in the C it strains, more the further it is pulled; out of it, it only runs.
                feel(Feel.RIB, if (oIsOut) 0.6f else 0.4f + 0.6f * o.getDistance() / O_COMES_OUT)
            }
        } else {
            oSpeed += (o * -260f - oSpeed * (if (oIsOut && !calm) 9f else 20f)) * h
            o += oSpeed * h
            if (oIsOut && o.getDistance() < O_GOES_IN) {
                oIsOut = false
                markSpeed += oSpeed * 0.12f
                o = Offset.Zero
                oSpeed = Offset.Zero
                squeezing += SQUEEZE_KICK
                if (!calm) shock()
                feel(Feel.SNAP)
            }
        }
        squeezing += (((if (by != null) 1 else 0) - squeeze) * 420 - 22 * squeezing) * h
        squeeze += squeezing * h
    }

    /** It gives a third of the way, and takes the O along. */
    private fun moveMark(h: Float) {
        val by = held as? Held.TheC
        val to = if (by != null) (finger - by.from) * 0.3f else Offset.Zero
        markSpeed += ((to - mark) * 300f - markSpeed * 15f) * h
        val before = mark.getDistance()
        mark += markSpeed * h
        val far = mark.getDistance()
        if (by != null) {
            if (strain.passes(abs(far - before) * 2)) feel(Feel.RIB, 0.45f + far / 60)
        } else {
            // Let go, it is felt at the end of each swing, softer and softer.
            val leaves = far > before
            if (outward && !leaves && far > 1 && touched) feel(Feel.WOBBLE, 0.5f + far / 30)
            outward = leaves
        }
    }

    private fun move(sticker: Sticker, h: Float) = with(sticker) {
        val by = (held as? Held.ASticker)?.takeIf { it.sticker === this }
        if (by != null) {
            val before = at
            at += (finger - by.grip - at) * (1 - exp(-45 * h))
            speed += ((at - before) / h - speed) * min(1f, h * 30)
            turning += (3 - turning) * h * 6
            if (ribs.passes((at - before).getDistance())) feel(Feel.RIB, 0.5f + speed.getDistance() / 1500)
        } else {
            // First they burst into place, then they float about it.
            val loose = age > LOOSE && !calm
            val pull = if (loose) 16f else 92f
            val drag = if (calm) 19f else if (loose) 1.9f else 11f
            if (age > carries.ordinal * 0.022f) {
                speed += ((home(this) - at) * pull - speed * drag) * h
                at += speed * h
            }
            turning += ((if (calm) 0f else idleTurn) - turning) * h * 0.9f
            if (age > LOOSE) {
                staysIn(this)
                haunts(this, h)
            }
        }
        turn += turning * h
        pressing += (((if (by != null) 1 else 0) - press) * 420 - 22 * pressing) * h
        press += pressing * h
    }

    /** Between its place and here may be the mark, and the pull home alone would hold it there for good. */
    private fun haunts(sticker: Sticker, h: Float) = with(sticker) {
        val far = (home(this) - at).getDistance()
        // Its speed would not tell: the pull adds to it in every step, and the wall takes it away again.
        stuck = if (far > ASTRAY && (at - was).getDistance() < STILL * h) stuck + h else 0f
        was = at
        if (stuck > STUCK_FOR) ghost = true
        // Not while a finger may be holding another in its place: it would only be pushed out again.
        if (ghost && far < ASTRAY / 2 && !isHeld) ghost = false
    }

    private fun home(sticker: Sticker): Offset {
        val i = sticker.carries.ordinal
        val floats = if (calm) Offset.Zero else Offset(sin(age * 1.1f + i * 1.9f) * 4, cos(age * 1.3f + i * 2.3f) * 5)
        return Offset(plan.left + sticker.carries.x, plan.top + sticker.carries.y) + floats
    }

    private fun staysIn(sticker: Sticker) = with(sticker) {
        val r = carries.radius
        val inside = Offset(at.x.coerceIn(r, plan.width - r), at.y.coerceIn(r, plan.height - r))
        val over = at - inside
        if (over == Offset.Zero) return
        at = inside
        if (over.x * speed.x > 0) {
            knock(speed.x)
            speed = Offset(-speed.x * EDGE_GIVES, speed.y)
        }
        if (over.y * speed.y > 0) {
            knock(speed.y)
            speed = Offset(speed.x, -speed.y * EDGE_GIVES)
        }
    }

    private fun bump(a: Sticker, b: Sticker) {
        if (a.ghost || b.ghost) return
        val apart = b.at - a.at
        val far = apart.getDistance().coerceAtLeast(0.01f)
        val over = a.carries.radius + b.carries.radius - far
        if (over <= 0) return
        val way = apart / far
        // One in the hand does not give.
        val holding = (held as? Held.ASticker)?.sticker
        val aGives = if (holding === a) 0f else if (holding === b) 1f else 0.5f
        a.at -= way * over * aGives
        b.at += way * over * (1 - aGives)
        val closing = (a.speed - b.speed).along(way)
        if (closing <= 0) return
        knock(closing)
        if (holding !== a) a.kicked(way * (-closing * BOUNCE * aGives), way)
        if (holding !== b) b.kicked(way * (closing * BOUNCE * (1 - aGives)), way)
    }

    /** A sticker against the mark, which does not give. */
    private fun bump(sticker: Sticker, wall: Offset, radius: Float, wallSpeed: Offset) {
        if (sticker.ghost || (held as? Held.ASticker)?.sticker === sticker) return
        val apart = wall - sticker.at
        val far = apart.getDistance().coerceAtLeast(0.01f)
        val over = sticker.carries.radius + radius - far
        if (over <= 0) return
        val way = apart / far
        sticker.at -= way * over
        val closing = (sticker.speed - wallSpeed).along(way)
        if (closing <= 0) return
        knock(closing)
        sticker.kicked(way * (-closing * BOUNCE), way)
    }

    private fun Sticker.kicked(by: Offset, way: Offset) {
        speed += by
        turning += (speed.x * way.y - speed.y * way.x) * 0.01f
    }

    /** The O went back in: a ring, and everything near it jumps. */
    private fun shock() {
        rings = rings + 0f
        for (sticker in stickers) {
            val from = sticker.at - plan.o
            val far = from.getDistance().coerceAtLeast(1f)
            val push = SHOCK * min(1f, 150 / far)
            sticker.speed += from / far * push
            sticker.turning += (if (sticker.carries.ordinal % 2 == 0) -1 else 1) * push * 0.012f
        }
        markSpeed += Offset(-SHOCK * 0.16f, 0f)
    }

    /** Felt only once a finger has set things going, and as hard as they meet. */
    private fun knock(speed: Float) {
        if (touched && abs(speed) > KNOCK_FELT) feel(Feel.BUMP, 0.4f + abs(speed) / 900)
    }

    private fun feel(feel: Feel, strength: Float = 1f) {
        felt += Felt(feel, strength.coerceAtMost(1f))
    }

    private fun Offset.along(way: Offset) = x * way.x + y * way.y

    companion object {
        const val RING_LASTS = 0.6f

        /** Seconds after the burst: when a finger can catch things, and when they start to float. */
        const val TOUCHABLE = 0.4f
        const val LOOSE = 1f

        private const val ASTRAY = 24f
        private const val STILL = 45f
        private const val STUCK_FOR = 0.25f
        private const val LONGEST_STEP = 0.008f
        private const val FASTEST_THROW = 2600f
        private const val O_RADIUS = 19 * OpeningPlan.MARK_UNIT
        private const val C_RADIUS = 26 * OpeningPlan.MARK_UNIT
        private const val O_COMES_OUT = 16 * OpeningPlan.MARK_UNIT
        private const val O_GOES_IN = 12f
        private const val SQUEEZE_KICK = 14f
        private const val SHOCK = 520f
        private const val EDGE_GIVES = 0.72f
        private const val BOUNCE = 1.75f
        private const val KNOCK_FELT = 70f
    }
}
