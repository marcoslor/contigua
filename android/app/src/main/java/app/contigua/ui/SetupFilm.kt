package app.contigua.ui

import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.drawscope.scale
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.vector.PathParser
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import app.contigua.ui.theme.CoLook
import app.contigua.ui.theme.CoShape
import app.contigua.ui.theme.Feel
import app.contigua.ui.theme.WideFamily
import app.contigua.ui.theme.drawCo
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.pow
import kotlin.math.sin

private const val TAU = 2 * PI.toFloat()

/** How far [t] is from [a] to [b], 0 to 1. */
internal fun prog(t: Float, a: Float, b: Float): Float = ((t - a) / (b - a)).coerceIn(0f, 1f)
internal fun easeOut(p: Float): Float = 1 - (1 - p).pow(3)
internal fun easeInOut(p: Float): Float = if (p < 0.5f) 4 * p * p * p else 1 - (-2 * p + 2).pow(3) / 2
internal fun easeIn(p: Float): Float = p * p * p
private fun mix(a: Float, b: Float, p: Float): Float = a + (b - a) * p

/** From 0 to 1, past it and back, [t] seconds after a push. */
private fun spring(t: Float, turns: Float, dies: Float): Float =
    if (t <= 0) 0f else 1 - exp(-dies * t) * cos(TAU * turns * t)

/** What the hand feels as a film goes from [from] to [to]. */
internal fun List<Pair<Float, Feel>>.between(from: Float, to: Float): List<Feel> =
    filter { (at, _) -> from < at && to >= at }.map { it.second }

/**
 * The opening's times, in seconds. A drop lands and floods the screen blue, the
 * O pops out of it, the C is drawn, the O drops in, and the words come. From
 * [JOIN] on, [Toys] has the mark and the stickers.
 */
internal object OpeningFilm {
    const val LANDS = 0.34f
    const val MARK = 0.4f
    const val JOIN = MARK + 0.86f
    const val WORDS = JOIN + 0.04f
    const val BUTTON = JOIN + 0.5f
    const val DONE = BUTTON + 0.45f

    val SCORE = listOf(
        0.02f to Feel.FALLS,
        0.24f to Feel.LANDS,
        MARK to Feel.POPS,
        MARK + 0.34f to Feel.DRAWS,
        JOIN to Feel.JOINS,
    )

    /** Pink until the blue has most of the screen. */
    fun groundIsLight(t: Float): Boolean = t < LANDS + 0.08f

    /** Whether the O drops in as the film goes from [from] to [to]. */
    fun joins(from: Float, to: Float): Boolean = from < JOIN && to >= JOIN
}

/** The second page's entrance: the blue screen becomes the icon in the Dock of the first picture (PHONE-35), which then plays. */
internal object MacFilm {
    const val WORDS_GONE = 0.16f
    const val LANDS = 0.62f
    const val SETTLED = 1.2f

    // Seconds into the Mac's own turn.
    const val CLICK = 0.75f
    const val OPENS = 1f
    const val FINDS = 3f
    const val FOUND = 3.15f
    const val SHUTS = 5.65f
    const val LOOP = 6.4f

    val SCORE = listOf(0.001f to Feel.SWALLOWS, LANDS to Feel.SNAP)
}

/**
 * Add a computer's two pictures (PHONE-37), in seconds. They take turns, so one thing moves at a time: the Mac's stays at
 * "Found it" while the browser's plays, and the browser's shows its code while the Mac's does.
 */
internal object AddFilm {
    const val BROWSER = 6.4f
    /** The Mac's window has said it all, and the pointer is home. */
    private const val HOLDS = 5.2f
    private const val SHUTTING = MacFilm.LOOP - MacFilm.SHUTS
    const val LOOP = HOLDS + BROWSER + SHUTTING

    // Seconds into the browser's turn.
    const val COMES = 0.35f
    const val READS = 1.75f
    const val LEAPS = 2.75f
    const val JOINS = 3.15f
    const val LEAVES = 4.1f
    const val BACK = BROWSER - 0.6f

    /** The one frame of each for a phone whose animations are off. */
    const val STILL_MAC = HOLDS
    const val STILL_BROWSER = READS - 0.3f

    /** The first time round only: a phone left on a desk must not go on buzzing. */
    val SCORE = listOf(
        MacFilm.CLICK to Feel.PRESS,
        MacFilm.CLICK + 0.34f to Feel.OPENS,
        MacFilm.FINDS to Feel.PRESS,
        MacFilm.FOUND + 1.15f to Feel.DONE,
        HOLDS + READS to Feel.PRESS,
        HOLDS + JOINS to Feel.JOINS,
    )

    /** The same pictures, one loop earlier, and never the first loop again. */
    fun wrap(t: Float): Float = if (t >= 2 * LOOP) t - LOOP else t

    /** Where the Mac's own loop is at [t]. */
    fun mac(t: Float): Float = (t % LOOP).let {
        when {
            it < HOLDS -> it
            it < HOLDS + BROWSER -> HOLDS
            else -> MacFilm.SHUTS + (it - HOLDS - BROWSER)
        }
    }

    /** Where the browser's turn is at [t]: at its start while it is not its turn. */
    fun browser(t: Float): Float = (t % LOOP - HOLDS).let { if (it < 0 || it >= BROWSER) 0f else it }
}

internal class FilmWords(val find: String, val found: String, val address: String = "", val touch: String = "")

private fun icon(data: String) = PathParser().parsePathString(data).toPath().apply { fillType = PathFillType.EvenOdd }

private val stickerIcons by lazy {
    mapOf(
        Carries.APPS to "M20,4H4C2.9,4 2,4.9 2,6v12c0,1.1 0.9,2 2,2h16c1.1,0 2,-0.9 2,-2V6C22,4.9 21.1,4 20,4zM20,18H4V9h16V18z",
        Carries.NOTIFICATIONS to "M20,2H4C2.9,2 2,2.9 2,4v18l4,-4h14c1.1,0 2,-0.9 2,-2V4C22,2.9 21.1,2 20,2z",
        Carries.PHOTOS to "M21,19V5c0,-1.1 -0.9,-2 -2,-2H5C3.9,3 3,3.9 3,5v14c0,1.1 0.9,2 2,2h14C20.1,21 21,20.1" +
            " 21,19zM8.5,13.5l2.5,3.01L14.5,12l4.5,6H5L8.5,13.5z",
        Carries.CLIPBOARD to "M16,1H4C2.9,1 2,1.9 2,3v14h2V3h12V1zM19,5H8C6.9,5 6,5.9 6,7v14c0,1.1 0.9,2 2,2h11c1.1,0 2,-0.9" +
            " 2,-2V7C21,5.9 20.1,5 19,5zM19,21H8V7h11V21z",
        Carries.FILES to "M10,4H4C2.9,4 2,4.9 2,6v12c0,1.1 0.9,2 2,2h16c1.1,0 2,-0.9 2,-2V8c0,-1.1 -0.9,-2 -2,-2h-8L10,4z",
        Carries.MUSIC to "M12,3v10.55C11.41,13.21 10.73,13 10,13c-2.21,0 -4,1.79 -4,4s1.79,4 4,4s4,-1.79 4,-4V7h4V3H12z",
        Carries.HOTSPOT to "M1,9l2,2c4.97,-4.97 13.03,-4.97 18,0l2,-2C16.93,2.93 7.08,2.93 1,9zM9,17l3,3l3,-3C13.35,15.34 10.66,15.34" +
            " 9,17zM5,13l2,2c2.76,-2.76 7.24,-2.76 10,0l2,-2C15.14,9.14 8.87,9.14 5,13z",
        Carries.PAGES to "M11.99,2C6.47,2 2,6.48 2,12s4.47,10 9.99,10C17.52,22 22,17.52 22,12S17.52,2" +
            " 11.99,2zM18.92,8h-2.95c-0.32,-1.25 -0.78,-2.45 -1.38,-3.56C16.43,5.07 17.96,6.35 18.92,8zM12,4.04c0.83,1.2" +
            " 1.48,2.53 1.91,3.96h-3.82C10.52,6.57 11.17,5.24 12,4.04zM4.26,14C4.1,13.36 4,12.69 4,12s0.1,-1.36" +
            " 0.26,-2h3.38C7.56,10.66 7.5,11.32 7.5,12s0.06,1.34 0.14,2H4.26zM5.08,16h2.95c0.32,1.25 0.78,2.45" +
            " 1.38,3.56C7.57,18.93 6.04,17.66 5.08,16zM8.03,8H5.08c0.96,-1.66 2.49,-2.93 4.33,-3.56C8.81,5.55 8.35,6.75" +
            " 8.03,8zM12,19.96c-0.83,-1.2 -1.48,-2.53 -1.91,-3.96h3.82C13.48,17.43 12.83,18.76" +
            " 12,19.96zM14.34,14H9.66C9.57,13.34 9.5,12.68 9.5,12s0.07,-1.35 0.16,-2h4.68C14.43,10.65 14.5,11.32" +
            " 14.5,12S14.43,13.34 14.34,14zM14.59,19.56c0.6,-1.11 1.06,-2.31 1.38,-3.56h2.95C17.96,17.65 16.43,18.93" +
            " 14.59,19.56zM16.36,14c0.08,-0.66 0.14,-1.32 0.14,-2s-0.06,-1.34 -0.14,-2h3.38C19.9,10.64 20,11.31" +
            " 20,12s-0.1,1.36 -0.26,2H16.36z",
    ).mapValues { icon(it.value) }
}

/** Draws one frame, [width] by [height] film units. It keeps nothing between frames. */
internal class Film(
    private val on: DrawScope,
    private val width: Float,
    private val height: Float,
    private val measurer: TextMeasurer,
    private val words: FilmWords,
) {
    private val plan = OpeningPlan(width, height)
    private val left = plan.left
    private val markX = plan.mark.x
    private val markY = plan.mark.y
    private val markUnit = OpeningPlan.MARK_UNIT

    fun opening(t: Float, toys: Toys) = with(on) {
        val look = CoLook.CONNECTED
        val cx = width / 2
        val cy = height * 0.4f
        drawRect(CoLook.PAUSED.ground, size = Size(width, height))
        if (t < OpeningFilm.LANDS) {
            val falls = easeIn(prog(t, 0f, 0.24f))
            val lands = sin(prog(t, 0.24f, OpeningFilm.LANDS) * PI.toFloat())
            val wide = DROP * (1 - 0.18f * falls * (1 - lands) + 0.5f * lands)
            val tall = DROP * (1 + 0.35f * falls * (1 - lands) - 0.4f * lands)
            drawOval(look.ground, Offset(cx - wide, mix(-40f, cy, falls) - tall), Size(wide * 2, tall * 2))
            return
        }
        val floods = prog(t, OpeningFilm.LANDS - 0.02f, OpeningFilm.LANDS + 0.24f)
        if (floods < 1) {
            blob(CoShape.FLOWER, cx, cy, DROP + easeOut(floods) * maxOf(width, height) * 1.2f, 1 - floods, t * 2, look.ground)
        } else {
            drawRect(look.ground, size = Size(width, height))
        }
        if (t < OpeningFilm.JOIN) markArrives(t, look, cx, cy) else markIsThere(toys, look)
    }

    private fun markArrives(t: Float, look: CoLook, cx: Float, cy: Float) {
        val s = t - OpeningFilm.MARK
        val flies = easeInOut(prog(s, 0.2f, 0.56f))
        val drops = easeIn(prog(t, OpeningFilm.JOIN - 0.17f, OpeningFilm.JOIN))
        val x = mix(mix((cx - markX) / markUnit - 58, 11f, flies), 0f, drops)
        val y = mix(mix((cy - markY) / markUnit - 35, -27f, flies) - 6 * sin(flies * PI.toFloat()), 0f, drops)
        val turned = prog(t, OpeningFilm.MARK, OpeningFilm.JOIN)
        co(
            look.ink, markUnit, markX, markY,
            drawn = easeInOut(prog(s, 0.34f, 0.8f)),
            away = Offset(x, y),
            grown = mix(2.3f * spring(s, 2f, 9f), 1f, flies),
            // A quarter turn by the time it drops in, so its eight lobes stand as they do at rest.
            turn = s * 126f * (1 - turned) + 90f * turned,
        )
    }

    private fun markIsThere(toys: Toys, look: CoLook) = with(on) {
        for (age in toys.rings) {
            val out = age / Toys.RING_LASTS
            val path = CoShape.FLOWER.path(plan.o.x, plan.o.y, 60 + easeOut(out) * 420, 0.75f, out)
            drawPath(path, look.ink, alpha = (1 - out) * 0.9f, style = Stroke(16 * (1 - out) + 1, join = StrokeJoin.Round))
        }
        co(
            look.ink, markUnit, markX + toys.mark.x, markY + toys.mark.y,
            away = toys.o / markUnit,
            grown = 1 - 0.1f * toys.squeeze.coerceIn(-1f, 1.3f),
            turn = toys.squeeze * 46,
            squeeze = toys.squeeze.coerceIn(0f, 1.2f),
        )
    }

    /** [gone] is how far they are back into the O. */
    fun stickers(toys: Toys, gone: Float) {
        if (toys.age <= 0 || gone >= 1) return
        for (sticker in toys.stickers) sticker(sticker, toys, gone)
    }

    private fun sticker(sticker: Sticker, toys: Toys, gone: Float) = with(on) {
        val look = sticker.carries.look
        val at = androidx.compose.ui.geometry.lerp(sticker.at, plan.o, gone)
        val radius = sticker.carries.radius * (1 + 0.14f * sticker.press) * mix(1f, 0.3f, gone) * minOf(1f, toys.age * 4)
        drawPath(sticker.carries.shape.path(at.x, at.y, radius, 1f, sticker.turn, sticker.press), look.ground)
        withTransform({
            translate(at.x, at.y)
            scale(radius / 22, radius / 22, Offset.Zero)
            translate(-12f, -12f)
        }) { drawPath(stickerIcons.getValue(sticker.carries), look.ink) }
    }

    // The Mac, drawn in the page's ink with the look's own colours in it.
    private val mac = Rect(Offset(left + 23f, 140f), Size(344f, 216f))
    private val dock = Rect(Offset(width / 2 - 126.5f, mac.bottom - 46f), Size(253f, 42f))
    private val icon = Offset(dock.left + 7 + 3 * 41f + ICON / 2, dock.center.y)
    private val window = Rect(Offset(mac.left + 62f, mac.top + 24f), Size(220f, 134f))

    private fun dip(m: Float) =
        if (m < 0) 0f else prog(m, MacFilm.CLICK - 0.1f, MacFilm.CLICK) * (1 - prog(m, MacFilm.CLICK, MacFilm.CLICK + 0.12f))

    /** The Mac, [m] seconds into its turn. Below zero its Dock still waits for its icon ([arrives]), and nobody is at it. */
    fun mac(m: Float) = on.translate(top = PICTURE_TOP - mac.top) {
        desk(CoLook.LOOKING)
        if (m < 0) return@translate
        macWindow(m, CoLook.LOOKING)
        shrinksToIcon(MacFilm.SETTLED * 2, m, dip(m), icon, 1f)
        pointer(m, dip(m), prog(m, 0f, 0.25f))
    }

    /** The opening's whole blue screen on its way to the Dock icon at [to], where one unit is [size] of these. */
    fun arrives(go: Float, to: Offset, size: Float) = shrinksToIcon(go, -1f, 0f, to, size)

    // The other computer: a monitor, whose browser is all there is on it.
    private val monitor = Rect(Offset(left + 41f, PICTURE_TOP), Size(308f, 198f))
    private val browser = Rect(monitor.left + 15, monitor.top + 14, monitor.right - 15, monitor.bottom - 14)
    private val page = Rect(browser.left, browser.top + 24, browser.right, browser.bottom)

    /** The phone reads the code in a browser, and its O leaps into the page's C; [b] seconds into it. */
    fun browser(b: Float) = with(on) {
        val look = CoLook.LOOKING
        val near = CoLook.CONNECTED
        val middle = monitor.center.x
        round(look.ink, Rect(middle - 21, monitor.bottom, middle + 21, PICTURE_BOTTOM - 8), 0f)
        round(look.ink, Rect(middle - 62, PICTURE_BOTTOM - 13, middle + 62, PICTURE_BOTTOM), 6f)
        round(look.ink, monitor.inflate(7f), 22f)
        round(CoLook.PAUSED.ground, monitor, 15f)

        val floods = easeIn(prog(b, AddFilm.READS + 0.1f, AddFilm.READS + 0.5f))
        val back = easeIn(prog(b, AddFilm.BACK, AddFilm.BACK + 0.4f))
        clipPath(Path().apply { addRoundRect(RoundRect(browser, CornerRadius(11f))) }) {
            drawRect(Color.White, browser.topLeft, browser.size)
            drawCircle(look.ink.copy(alpha = 0.3f), 4.5f, Offset(browser.left + 15, browser.top + 12))
            round(look.ink.copy(alpha = 0.12f), Rect(browser.left + 28, browser.top + 5, browser.right - 12, browser.top + 19), 7f)
            line(words.address, browser.left + 36, browser.top + 12, 8.5f, look.ink)
            clipRect(page.left, page.top, page.right, page.bottom) {
                drawRect(look.ground, page.topLeft, page.size)
                scanned(page.center, look)
                if (floods > 0) blob(CoShape.BURST, page.center.x, page.center.y, floods * 200, 1 - floods, b, near.ground)
                word(words.touch, middle, page.bottom - 17, 19f, near.headline, easeOut(prog(b, AddFilm.JOINS + 0.1f, AddFilm.JOINS + 0.4f)), near.ink)
            }
        }

        // It comes in from the edge of the screen, leaning, and stands straight to read.
        val comes = spring(b - AddFilm.COMES, 0.9f, 6f)
        val leaves = easeIn(prog(b, AddFilm.LEAVES, AddFilm.LEAVES + 0.5f))
        val away = width + PHONE_WIDTH - middle
        val phone = Offset(middle + mix(mix(away, READS_AT.x, comes), away, leaves), page.center.y + READS_AT.y + 30 * leaves)
        if (b > AddFilm.COMES && leaves < 1) phoneReads(b, phone, 14 * (1 - comes) + 10 * leaves, floods)

        val drawn = easeInOut(prog(b, AddFilm.READS + 0.4f, AddFilm.LEAPS + 0.1f))
        if (drawn > 0 && back < 1) clipRect(page.left, page.top, width + PHONE_WIDTH, page.bottom + 40) {
            val at = Offset(middle - HALF_X * PAGE_MARK, page.top + 17)
            val leap = easeInOut(prog(b, AddFilm.LEAPS, AddFilm.JOINS))
            val from = (phone - at) / PAGE_MARK - O_IN_MARK
            val click = b - AddFilm.JOINS
            co(
                near.ink, PAGE_MARK, at.x, at.y, drawn,
                away = Offset(from.x * (1 - leap), from.y * (1 - leap) - 26 * sin(leap * PI.toFloat())),
                grown = spring(b - AddFilm.READS - 0.45f, 2f, 9f).coerceAtLeast(0f) *
                    (if (click > 0) 1 + 0.2f * exp(-9 * click) * sin(TAU * 2.6f * click) else 1f),
                turn = 90 * leap,
            )
        }
        // The page starts again, over the mark.
        if (back > 0) clipPath(Path().apply { addRoundRect(RoundRect(browser, CornerRadius(11f))) }) {
            clipRect(page.left, page.top, page.right, page.bottom) {
                clipPath(CoShape.FLOWER.path(page.center.x, page.center.y, back * 200, 1 - back, b)) {
                    drawRect(look.ground, page.topLeft, page.size)
                    scanned(page.center, look)
                }
            }
        }
    }

    private fun scanned(at: Offset, look: CoLook) = code(at.x - 38, at.y - 38, 76f, look.ink)

    /** The phone and what its camera sees: the code, until it has read it. */
    private fun phoneReads(b: Float, at: Offset, lean: Float, floods: Float) = with(on) {
        val look = CoLook.LOOKING
        val body = Rect(at - Offset(PHONE_WIDTH / 2, PHONE_HEIGHT / 2), Size(PHONE_WIDTH, PHONE_HEIGHT))
        val screen = body.deflate(5f)
        rotate(lean, at) {
            // An edge in the ground's colour keeps it off the monitor behind it.
            round(look.ground, body.inflate(3f), 17f)
            round(look.ink, body, 14f)
            clipPath(Path().apply { addRoundRect(RoundRect(screen, CornerRadius(9f))) }) {
                drawRect(CoLook.NEEDS_YOU.ground, screen.topLeft, screen.size)
                code(at.x - 17, at.y - 17, 34f, look.ink)
                // The corners close in on it, and hold.
                val holds = spring(b - AddFilm.READS + 0.4f, 1.6f, 9f)
                val side = mix(29.5f, 26f, holds)
                for ((x, y) in listOf(-1f to -1f, 1f to -1f, 1f to 1f, -1f to 1f)) {
                    val corner = Path().apply {
                        moveTo(at.x + x * side, at.y + y * (side - 9))
                        lineTo(at.x + x * side, at.y + y * side)
                        lineTo(at.x + x * (side - 9), at.y + y * side)
                    }
                    drawPath(corner, look.ink, style = Stroke(2.8f, join = StrokeJoin.Round))
                }
                if (floods > 0) blob(CoShape.BURST, at.x, at.y, floods * 100, 1 - floods, b, CoLook.CONNECTED.ground)
            }
        }
    }

    /** One small line from [x], its middle at [y]. */
    private fun line(text: String, x: Float, y: Float, size: Float, color: Color) = with(on) {
        val laid = laid(text, TextStyle(fontWeight = FontWeight.Medium, fontSize = size.sp))
        val k = 1 / density / fontScale
        withTransform({
            translate(x, y - laid.size.height * k / 2)
            scale(k, k, Offset.Zero)
        }) { drawText(laid, color) }
    }

    private fun desk(look: CoLook) = with(on) {
        round(look.ink, mac.inflate(7f), 22f)
        round(look.ink, Rect(mac.left - 19, mac.bottom + 11, mac.right + 19, mac.bottom + 24), 6f)
        round(CoLook.NEEDS_YOU.ground, mac, 15f)
        for ((x, w) in listOf(16f to 16f, 37f to 22f, 64f to 14f, mac.width - 46 to 30f)) {
            round(CoLook.NEEDS_YOU.ink.copy(alpha = 0.85f), Rect(Offset(mac.left + x, mac.top + 11), Size(w, 4f)), 2f)
        }
        round(CoLook.NEEDS_YOU.ink.copy(alpha = 0.16f), dock, 13f)
        listOf(CoShape.CIRCLE, CoShape.CLOVER, CoShape.COOKIE, null, CoShape.PUFF, CoShape.FLOWER).forEachIndexed { index, shape ->
            if (shape != null) {
                blob(shape, dock.left + 7 + index * 41f + ICON / 2, icon.y, ICON / 2 - 2, 1f, 0f, CoLook.NEEDS_YOU.ink.copy(alpha = 0.42f))
            }
        }
    }

    /** Contigua's window: it grows out of the icon, finds the phone when asked, and goes back in. */
    private fun macWindow(m: Float, look: CoLook) = with(on) {
        val open = spring(m - MacFilm.OPENS, 1.9f, 8f).coerceIn(0f, 1.2f) *
            (1 - easeInOut(prog(m, MacFilm.SHUTS, MacFilm.SHUTS + 0.4f)))
        if (open < 0.02f) return
        val welcome = CoLook.PAUSED
        val middle = window.width / 2
        withTransform({
            translate(mix(icon.x, window.center.x, open), mix(icon.y, window.center.y, open))
            scale(open, open, Offset.Zero)
            translate(-middle, -window.height / 2)
        }) {
            val edge = Path().apply { addRoundRect(RoundRect(Rect(Offset.Zero, window.size), CornerRadius(13f))) }
            clipPath(edge) {
                drawRect(welcome.ground, size = window.size)
                code(middle - 29, 17f, 58f, welcome.ink)
                val press = prog(m, MacFilm.FINDS - 0.1f, MacFilm.FINDS) * (1 - prog(m, MacFilm.FINDS + 0.02f, MacFilm.FINDS + 0.16f))
                pill(words.find, middle, 104f, welcome, 1 - 0.09f * press)
                val turns = easeIn(prog(m, MacFilm.FOUND, MacFilm.FOUND + 0.32f))
                if (turns > 0) {
                    blob(CoShape.BURST, middle, 104f, turns * 230, 1 - turns, m, look.ground)
                    val there = prog(m, MacFilm.FOUND + 0.22f, MacFilm.FOUND + 0.42f)
                    val q = m - MacFilm.FOUND - 0.4f
                    val looks = if (q < 0.75f) maxOf(0f, sin(q * 7)) * 0.5f else 0f
                    co(look.ink.copy(alpha = there), 0.86f, middle - 46, 20f, away = Offset(29f, -13f) * (1 - looks))
                    if (q > 0.75f) word(words.found, middle, 106f, 21f, FontWeight.Medium, easeOut(prog(q, 0.75f, 1f)), look.ink)
                }
                for (x in listOf(13f, 24f, 35f)) drawCircle(lerp(welcome.ink, look.ink, turns), 3.4f, Offset(x, 13f))
            }
        }
    }

    /** The opening's whole blue screen, on its way to being the icon it always was; then the icon. */
    private fun shrinksToIcon(go: Float, m: Float, dip: Float, to: Offset, size: Float) = with(on) {
        val p = easeInOut(prog(go, 0.05f, MacFilm.LANDS))
        val after = go - MacFilm.LANDS
        val land = if (after > 0) 1 + 0.16f * exp(-9 * after) * sin(TAU * 2.6f * after) else 1f
        val hops = if (m < 0) 0f else prog(m, MacFilm.CLICK + 0.06f, MacFilm.CLICK + 0.62f)
        val hop = -13 * abs(sin(hops * TAU)) * (1 - hops * 0.5f)
        val give = land * (1 - 0.12f * dip)
        val w = mix(width, ICON * size, p)
        val h = mix(height, ICON * size, 1 - (1 - p).pow(1.5f))
        val x = mix(width / 2, to.x, p)
        val y = mix(height / 2, to.y, p) + hop
        val look = CoLook.CONNECTED
        round(look.ground, Rect(Offset(x - w * give / 2, y - h * give / 2), Size(w * give, h * give)), mix(0f, 8.5f * size, p))
        val unit = mix(markUnit * w / width, 0.245f * size, easeIn(p)) * give
        val stays = w / width * (1 - p)
        co(
            look.ink, unit,
            x + (markX + HALF_X * markUnit - width / 2) * stays - HALF_X * unit,
            y + (markY + HALF_Y * markUnit - height / 2) * stays - HALF_Y * unit,
        )
    }

    private fun pointer(m: Float, dip: Float, there: Float) = with(on) {
        val home = Offset(mac.right - 34, mac.top + 96)
        val onIcon = icon + Offset(1f, 2f)
        val onButton = Offset(window.center.x + 26, window.top + 106)
        val a = easeInOut(prog(m, 0.05f, 0.66f))
        var at = androidx.compose.ui.geometry.lerp(home, onIcon, a) - Offset(0f, 14 * sin(a * PI.toFloat()))
        at = androidx.compose.ui.geometry.lerp(at, onButton, easeInOut(prog(m, 1.95f, 2.75f)))
        at = androidx.compose.ui.geometry.lerp(at, home, easeInOut(prog(m, 4f, 4.8f)))
        val press = maxOf(dip, prog(m, MacFilm.FINDS - 0.1f, MacFilm.FINDS) * (1 - prog(m, MacFilm.FINDS, MacFilm.FINDS + 0.12f)))
        withTransform({
            translate(at.x, at.y)
            scale(1 - 0.18f * press, 1 - 0.18f * press, Offset.Zero)
        }) {
            drawPath(arrow, Color.White, alpha = there, style = Stroke(3f, join = StrokeJoin.Round))
            drawPath(arrow, Color(0xFF111111), alpha = there)
        }
    }

    /** The mark, its left edge at [x] and its top at [y], [unit] film units to one of its own. */
    private fun co(
        ink: Color, unit: Float, x: Float, y: Float, drawn: Float = 1f, away: Offset = Offset.Zero,
        grown: Float = 1f, turn: Float = 0f, squeeze: Float = 0f,
    ) = with(on) {
        withTransform({
            translate(x, y)
            scale(unit, unit, Offset.Zero)
        }) { drawCo(ink, drawn, away, grown, turn, squeeze) }
    }

    private fun blob(shape: CoShape, x: Float, y: Float, radius: Float, life: Float, turn: Float, color: Color) =
        on.drawPath(shape.path(x, y, radius, life, turn), color)

    private fun round(color: Color, rect: Rect, corner: Float) =
        on.drawRoundRect(color, rect.topLeft, rect.size, CornerRadius(corner))

    /** One line, its foot at [y], [risen] of the way out of it. */
    private fun word(text: String, x: Float, y: Float, size: Float, weight: FontWeight, risen: Float, color: Color) = with(on) {
        if (risen <= 0) return
        val laid = laid(text, TextStyle(fontFamily = WideFamily, fontWeight = weight, fontSize = size.sp))
        val k = 1 / density / fontScale
        val w = laid.size.width * k
        val h = laid.size.height * k
        // A long word in another language still fits.
        val fits = minOf(1f, (FILM_WIDTH - 40) / w)
        clipRect(left = -width, right = width * 2, top = y - laid.firstBaseline * k, bottom = y - laid.firstBaseline * k + h) {
            withTransform({
                translate(x - w * fits / 2, y - laid.firstBaseline * k * fits + h * (1 - risen))
                scale(k * fits, k * fits, Offset.Zero)
            }) { drawText(laid, color) }
        }
    }

    private fun laid(text: String, style: TextStyle) = measurer.measure(text, style, maxLines = 1, softWrap = false)

    private fun pill(text: String, x: Float, y: Float, look: CoLook, scale: Float) = with(on) {
        val laid = laid(text, TextStyle(fontWeight = FontWeight.SemiBold, fontSize = 12.sp))
        val k = 1 / density / fontScale
        val w = laid.size.width * k
        val h = laid.size.height * k
        scale(scale, Offset(x, y)) {
            round(look.ink, Rect(Offset(x - w / 2 - 14, y - 14), Size(w + 28, 28f)), 14f)
            withTransform({
                translate(x - w / 2, y - h / 2)
                scale(k, k, Offset.Zero)
            }) { drawText(laid, look.ground) }
        }
    }

    /** What the Mac's first window shows: a code, here for its look only. */
    private fun code(x: Float, y: Float, side: Float, ink: Color) = with(on) {
        round(Color.White, Rect(x - 7, y - 7, x + side + 7, y + side + 7), 13f)
        val n = 13
        val c = side / n
        for (row in 0 until n) for (column in 0 until n) {
            val corner = (row < 4 && (column < 4 || column > n - 5)) || (row > n - 5 && column < 4)
            if (!corner && (row * 7 + column * 13 + row * column * 5) % 5 < 2) {
                drawRect(ink, Offset(x + column * c, y + row * c), Size(c + 0.2f, c + 0.2f))
            }
        }
        for ((column, row) in listOf(0 to 0, n - 3 to 0, 0 to n - 3)) {
            round(ink, Rect(Offset(x + column * c, y + row * c), Size(3 * c, 3 * c)), 2.5f)
            drawRect(Color.White, Offset(x + (column + 0.75f) * c, y + (row + 0.75f) * c), Size(1.5f * c, 1.5f * c))
        }
    }

    companion object {
        private const val ICON = 34f
        private const val DROP = 30f

        /** Add a computer's pictures: how tall each is, and where its computer begins and ends. */
        const val PICTURE_HEIGHT = 262f
        private const val PICTURE_TOP = 9f
        private const val PICTURE_BOTTOM = 248f
        private const val PAGE_MARK = 0.95f
        private const val PHONE_WIDTH = 72f
        private const val PHONE_HEIGHT = 136f
        private val READS_AT = Offset(92f, 34f)

        /** Where the Mac's Dock keeps Contigua's icon, in a picture [width] wide. */
        fun dockIcon(width: Float) = Offset(width / 2 + 20.5f, PICTURE_TOP + 191f)

        /** The O's middle, in the mark's own units. */
        private val O_IN_MARK = Offset(58f, 35f)

        /** The middle of the joined mark, in its own units. */
        private const val HALF_X = 39f
        private const val HALF_Y = 29f

        private val arrow = Path().apply {
            moveTo(0f, 0f)
            for ((x, y) in listOf(0f to 17f, 4.2f to 13.2f, 7f to 19.4f, 10f to 18f, 7.3f to 12f, 13f to 12f)) lineTo(x, y)
            close()
        }
    }
}
