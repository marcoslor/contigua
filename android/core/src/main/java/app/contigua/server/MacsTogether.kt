package app.contigua.server

import app.contigua.app.distinctNames
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/** One app or link window as the phone counts it (WIN-32): whose it is, and what runs in it. */
data class MacWindow<out M>(
    val mac: M,
    val stream: Int,
    val displayId: Int,
    /** The app it shows; null while a link's app is not known yet. */
    val pkg: String?,
    /** Its task, 0 when the phone could not read one. */
    val taskId: Int,
)

/** What a Mac asks to open (docs/PROTOCOL.md `window.open`, `link.open`). */
data class OpenAsk<out M>(
    val mac: M,
    val stream: Int,
    /** The app that will show; null when only Android can say. */
    val pkg: String?,
    /** The app can run a second time (WIN-24). */
    val multi: Boolean = false,
    val newInstance: Boolean = false,
    /** A person asked just now; false never takes an app from another Mac (WIN-94). */
    val take: Boolean = true,
)

sealed interface OpenPlan<out M> {
    /** One more window; [newInstance] when it has to be another instance of the app. */
    data class Open(val newInstance: Boolean) : OpenPlan<Nothing>

    /** The app runs once and [from] has it: its task moves here (WIN-92). */
    data class Take<M>(val from: MacWindow<M>) : OpenPlan<M>

    /** Nobody asked just now, and [by] has the app (WIN-94). */
    data class InUse<M>(val by: MacWindow<M>) : OpenPlan<M>

    /** The phone runs as many windows as it can (WIN-32). */
    data object TooMany : OpenPlan<Nothing>
}

/** Which window an open becomes, over the windows of every connected Mac. Pure. */
internal object WindowOwners {
    fun <M> plan(windows: List<MacWindow<M>>, ask: OpenAsk<M>, max: Int = WindowCap.MAX_WINDOWS): OpenPlan<M> {
        val open = windows.filterNot { it.mac == ask.mac && it.stream == ask.stream }
        val elsewhere = open.lastOrNull { ask.pkg != null && it.pkg == ask.pkg && it.mac != ask.mac }
        if (elsewhere != null && !ask.multi) {
            // The one task moves, so the phone runs no more windows than before.
            return if (ask.take) OpenPlan.Take(elsewhere) else OpenPlan.InUse(elsewhere)
        }
        if (open.size >= max) return OpenPlan.TooMany
        // Without a new instance Android would move the other Mac's task here.
        return OpenPlan.Open(ask.newInstance || elsewhere != null)
    }

    /**
     * A new task of [pkg] belongs to another Mac than [mac]: it is that Mac's
     * window, on its display ([displayId], null when not known yet), or that
     * Mac is opening the app, or a link that may be any app, right now.
     */
    fun <M> isAnothers(windows: List<MacWindow<M>>, mac: M, taskId: Int, displayId: Int?, pkg: String): Boolean =
        windows.any {
            it.mac != mac && when {
                it.taskId == taskId || (displayId != null && it.displayId == displayId) -> true
                it.taskId <= 0 -> it.pkg == null || it.pkg == pkg
                else -> false
            }
        }
}

/** The paired Macs' names as the phone says them (PAIR-46). */
internal fun distinctMacNames(paired: List<PairedClient>): Map<String, String> =
    distinctNames(paired.map { it.clientId to it.name })

/** Another connected Mac, as `state.others` names it (PAIR-46). */
data class OtherMac(val name: String, val windows: Int)

/** One Mac's session, as the others' business reaches it. Calls come from their threads. */
interface MacMember {
    val macClientId: String?

    /** Authenticated and open. */
    val isReady: Boolean

    val takesShares: Boolean get() = true

    /** Its app and link windows open now. */
    fun appWindows(): List<MacWindow<MacMember>>

    /** The app in [stream] is being moved away: its empty display is not its end. */
    fun leaving(stream: Int, on: Boolean)

    /** The app in [stream] is on [mac] now: the window closes here (WIN-92). */
    fun movedToMac(stream: Int, mac: String)

    /** Another Mac came, left, or has a different number of windows. */
    fun othersChanged()

    /** An image copied on another Mac (SHARE-38). */
    fun imageCopied(image: ClipImage)
}

/**
 * The Macs connected to this phone, together (#558): how many windows they have
 * between them, which one has an app, which was used last, and what each hears
 * about the others. The windows themselves are the sessions'; this asks for them.
 */
class MacsTogether(
    private val paired: () -> List<PairedClient>,
    private val log: (String) -> Unit = {},
    /** Runs what may wait for a slow Mac: never the thread of the Mac that caused it. */
    private val background: Executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "contigua-macs").apply { isDaemon = true }
    },
) {
    /** In the order they connected. */
    private val members = CopyOnWriteArrayList<MacMember>()

    /** Guards [opening] and [order]; a member's own locks may be taken under it, never the other way. */
    private val lock = Any()

    /** Windows a session is creating: counted before they exist (WIN-32). */
    private val opening = ArrayList<MacWindow<MacMember>>()

    /** The Macs by last use, the newest at the end. */
    @Volatile private var order: List<MacMember> = emptyList()

    /** One open of an app at a time, or two Macs could both find it free. */
    private val appLocks = ConcurrentHashMap<String, ReentrantLock>()

    fun join(member: MacMember) {
        if (!members.addIfAbsent(member)) return
        synchronized(lock) { order = order + member }
        changed(member)
    }

    fun leave(member: MacMember) {
        if (!members.remove(member)) return
        synchronized(lock) {
            order = order - member
            opening.removeAll { it.mac === member }
        }
        changed(member)
    }

    /** [member]'s windows changed; the others may show it. */
    fun changed(member: MacMember) {
        for (other in members) if (other !== member) other.othersChanged()
    }

    /** The person opened, clicked, typed or scrolled in one of [member]'s windows. */
    fun used(member: MacMember) {
        if (order.lastOrNull() === member) return
        synchronized(lock) { if (member in order) order = order - member + member }
    }

    /** The connected Macs, the one used last first (SHARE-39). */
    fun byLastUse(): List<MacMember> = synchronized(lock) { order }.reversed().filter { it.isReady }

    fun nameOf(member: MacMember): String {
        val id = member.macClientId ?: return ""
        return distinctMacNames(paired())[id].orEmpty()
    }

    /** `state.others` for [member]; empty while it is alone. */
    fun others(member: MacMember): List<OtherMac> {
        val names = distinctMacNames(paired())
        return members.filter { it !== member && it.isReady }
            .map { OtherMac(names[it.macClientId].orEmpty(), it.appWindows().size) }
    }

    /** Runs [open] while no other Mac opens [pkg]. */
    fun <T> whileOpening(pkg: String?, open: () -> T): T {
        if (pkg == null) return open()
        return appLocks.computeIfAbsent(pkg) { ReentrantLock(true) }.withLock(open)
    }

    /**
     * Decides an open and, when it may go on, counts it from now on. The caller
     * ends with [opened] whatever happens.
     */
    fun plan(ask: OpenAsk<MacMember>): OpenPlan<MacMember> = synchronized(lock) {
        val plan = WindowOwners.plan(windows(), ask)
        if (plan is OpenPlan.Open || plan is OpenPlan.Take) {
            opening.add(MacWindow(ask.mac, ask.stream, displayId = -1, pkg = ask.pkg, taskId = 0))
        }
        plan
    }

    /** The window exists now, or never will: the session's own list counts from here. */
    fun opened(member: MacMember, stream: Int) {
        synchronized(lock) { opening.removeAll { it.mac === member && it.stream == stream } }
    }

    /** Whether one more window fits, for the requests that never take an app (`window.adopt`). */
    fun fits(member: MacMember, stream: Int): Boolean =
        WindowCap.allows(synchronized(lock) { windows() }.count { !(it.mac === member && it.stream == stream) })

    /** The other Mac whose window [displayId] is, by name; null when it is nobody else's. */
    fun macOnDisplay(displayId: Int, except: MacMember): String? {
        val owner = synchronized(lock) { windows() }.firstOrNull { it.displayId == displayId && it.mac !== except }
        return owner?.let { nameOf(it.mac) }
    }

    /** Whether a task that just appeared is another Mac's window: only that Mac hears of it (WIN-44, WIN-92). */
    fun isAnothers(member: MacMember, taskId: Int, displayId: Int?, pkg: String): Boolean =
        WindowOwners.isAnothers(synchronized(lock) { windows() }, member, taskId, displayId, pkg)

    /** Every open window's task: closing one window never ends another's app (WIN-31, WIN-95). */
    fun openTasks(): Set<Int> = synchronized(lock) { windows() }.mapNotNullTo(HashSet()) { w -> w.taskId.takeIf { it > 0 } }

    /** An image from [from]'s clipboard is on the phone's: the others with sharing on get it (SHARE-38). */
    fun imageCopied(from: MacMember, image: ClipImage) {
        val others = members.filter { it !== from }
        if (others.isEmpty()) return
        background.execute {
            for (other in others) {
                runCatching { other.imageCopied(image) }
                    .onFailure { log("clip image: not passed on: ${it.javaClass.simpleName}") }
            }
        }
    }

    /** The lock is held. A window being opened again under its number is counted once. */
    private fun windows(): List<MacWindow<MacMember>> {
        val open = members.flatMap { it.appWindows() }
        val coming = opening.filterNot { new -> open.any { it.mac === new.mac && it.stream == new.stream } }
        return open + coming
    }
}
