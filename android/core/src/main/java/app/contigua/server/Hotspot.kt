package app.contigua.server

import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/**
 * The phone's saved hotspot, as `hotspot.join` carries it. The name is raw
 * bytes in hex (an SSID need not be UTF-8); a null passphrase is an open one.
 * [toString] is closed: neither value may reach a log (R-PRIV-1, R-KEY-2).
 */
class HotspotNetwork(val ssidHex: String, val passphrase: String?) {
    override fun toString(): String = "HotspotNetwork"
}

/** What the hotspot shares: the Wi-Fi the phone stays on, or its mobile data. */
enum class HotspotShare(val wire: String) {
    WIFI("wifi"),
    MOBILE("mobile");

    companion object {
        fun fromWire(value: String?): HotspotShare? = entries.firstOrNull { it.wire == value }
    }
}

/** Whether the phone's mobile data can be shared now, and why not (`state.hotspotMobile`). */
enum class MobileData(val wire: String?) {
    READY(null),
    NO_SIM("no_sim"),
    OFF("off"),
    NO_SIGNAL("no_signal"),
}

/** `state.hotspot`, `state.hotspotShare`, `state.hotspotShares` and `state.hotspotMobile`. */
data class HotspotStatus(
    val on: Boolean,
    /** What it shares, whoever turned it on; null while it is off. */
    val share: HotspotShare?,
    /** What this phone can share now. */
    val shares: List<HotspotShare>,
    val mobile: MobileData = MobileData.READY,
)

/** The platform's side: the person's own saved hotspot, started and stopped as it is. */
interface HotspotPlatform {
    /** The saved configuration; null when it cannot be read. It is never written. */
    fun saved(): HotspotNetwork?

    /** Whether the hotspot is on; null on a phone that cannot run one. */
    fun isOn(): Boolean?

    /**
     * Whether this phone has a Wi-Fi to share, or one Contigua switched off, and
     * can stay on it with its hotspot on.
     */
    fun sharesWifi(): Boolean

    /** Whether the phone is on a Wi-Fi network: that is what a hotspot then shares. */
    fun onWifi(): Boolean

    /** Read from settings and signal alone: it wakes no radio. */
    fun mobileData(): MobileData

    /**
     * Whether mobile data reaches the internet, with the Wi-Fi left as it is;
     * [done] is called once, from any thread, within [HotspotMachine.CHECK_SECONDS].
     */
    fun checkInternet(done: (Boolean) -> Unit)

    /** Start it as saved; [done] is called once, from any thread. */
    fun start(done: (Boolean) -> Unit)

    /** Stop it; [done] is called once, when the radio is down or has had long enough. */
    fun stop(done: () -> Unit)

    /** Switch the phone's Wi-Fi off, remembering that it was on; false when the phone refused. */
    fun wifiOff(): Boolean

    /** Undo [wifiOff]; does nothing when Contigua did not switch it off. */
    fun wifiBack()

    /**
     * Whether a hotspot of Contigua's is on, written down so that a service
     * that died without stopping it can: [recover] runs before anything else.
     */
    fun remember(held: Boolean)

    /** Stop and undo what an earlier, dead service left behind. */
    fun recover()

    /** Every change, whoever made it; null when the platform has no listener. */
    fun listen(onChange: (Boolean) -> Unit): AutoCloseable?
}

/**
 * The hotspot's lifecycle (docs/specs/controls.md CTRL-18 to CTRL-27).
 *
 * Starting a hotspot can take the phone off the Wi-Fi the Mac reaches it on, and
 * sharing mobile data always does, so the Mac may lose the only way it has to
 * turn it off again. A hotspot Contigua started is therefore held against a
 * clock: with no Mac session it goes off and the Wi-Fi comes back. One the person
 * started ([State.Off] here, whatever the radio does) is never turned off by it;
 * only the Wi-Fi it was asked to switch off is given back ([State.Borrowed]).
 */
object HotspotMachine {
    const val TICK_SECONDS = 15L

    /** How long mobile data has to show it reaches the internet. */
    const val CHECK_SECONDS = 10L

    /** Ticks with a Mac in a row before its return counts: longer than a dead session lingers. */
    const val PROVEN_TICKS = 6

    /** 90 s with no Mac before one has come back, or with no answer to a start. */
    const val UNPROVEN_MISSES = 6

    /** 10 min with no Mac after one has. */
    const val PROVEN_MISSES = 40

    sealed interface State {
        /** Contigua holds nothing: off, or on by the person's own hand. */
        data object Off : State
        /** Asking whether mobile data reaches the internet; nothing has changed yet. */
        data class Checking(/** The person's own hotspot is on meanwhile. */ val own: Boolean = false) : State
        data class Starting(val share: HotspotShare, val waited: Int = 0) : State
        /** On, started by Contigua, no Mac seen to stay yet. */
        data class Unproven(val share: HotspotShare, val seen: Int = 0, val missed: Int = 0) : State
        /** On, started by Contigua, and a Mac came back. */
        data class Proven(val share: HotspotShare, val missed: Int = 0) : State
        /** The person's own, sharing mobile data because the Mac asked: only the Wi-Fi is Contigua's to undo. */
        data class Borrowed(val missed: Int = 0) : State
        /** Waiting for the radio to go down; the platform refuses a start before that. */
        data class Stopping(val next: HotspotShare? = null) : State
    }

    sealed interface Event {
        /** The Mac asked for it; [sharing] is what the hotspot shares already, null while it is off. */
        data class MacOn(val share: HotspotShare, val sharing: HotspotShare?) : Event
        data object MacOff : Event
        /** The answer to [Action.CHECK]. */
        data class Checked(val ok: Boolean) : Event
        data class Started(val ok: Boolean) : Event
        data object Stopped : Event
        /** The platform reports it off, whoever stopped it. */
        data object WentOff : Event
        data class Tick(val session: Boolean) : Event
    }

    enum class Action { CHECK, NO_INTERNET, SEND_NETWORK, WIFI_OFF, WIFI_BACK, START, STOP, REFUSE, START_CLOCK, STOP_CLOCK }

    data class Step(val state: State, val actions: List<Action> = emptyList())

    fun step(state: State, event: Event): Step = when (state) {
        State.Off -> when (event) {
            is Event.MacOn -> when {
                event.sharing == null -> ask(event.share)
                event.wantsMobileInstead -> Step(State.Checking(own = true), listOf(Action.CHECK))
                else -> Step(state, listOf(Action.SEND_NETWORK))
            }
            Event.MacOff -> Step(State.Stopping(), listOf(Action.STOP))
            is Event.Checked, is Event.Started, Event.Stopped, Event.WentOff, is Event.Tick -> Step(state)
        }
        // The Wi-Fi can still be off from the hotspot that has just stopped.
        is State.Checking -> when (event) {
            is Event.MacOn -> when {
                event.sharing == null -> ask(event.share)
                event.wantsMobileInstead -> Step(State.Checking(own = true), listOf(Action.CHECK))
                else -> Step(State.Off, listOf(Action.WIFI_BACK, Action.SEND_NETWORK))
            }
            Event.MacOff -> Step(State.Stopping(), listOf(Action.STOP))
            is Event.Checked -> when {
                !event.ok -> Step(State.Off, listOf(Action.WIFI_BACK, Action.NO_INTERNET))
                state.own -> Step(State.Borrowed(), listOf(Action.SEND_NETWORK, Action.WIFI_OFF, Action.START_CLOCK))
                else -> send(HotspotShare.MOBILE)
            }
            is Event.Started, Event.Stopped, Event.WentOff, is Event.Tick -> Step(state)
        }
        is State.Starting -> when (event) {
            is Event.MacOn -> change(state, state.share, event.share) { state.copy(share = it) }
            is Event.Checked -> checked(state, state.share, event.ok) { state.copy(share = it) }
            Event.MacOff -> release()
            is Event.Started ->
                if (event.ok) Step(State.Unproven(state.share))
                else Step(State.Off, listOf(Action.STOP_CLOCK, Action.WIFI_BACK, Action.REFUSE))
            Event.Stopped, Event.WentOff -> Step(state)
            is Event.Tick ->
                if (state.waited + 1 >= UNPROVEN_MISSES) release()
                else Step(state.copy(waited = state.waited + 1))
        }
        is State.Unproven -> when (event) {
            is Event.MacOn -> change(state, state.share, event.share) { state.copy(share = it) }
            is Event.Checked -> checked(state, state.share, event.ok) { state.copy(share = it) }
            Event.MacOff -> release()
            is Event.Started, Event.Stopped -> Step(state)
            Event.WentOff -> Step(State.Off, listOf(Action.STOP_CLOCK, Action.WIFI_BACK))
            is Event.Tick -> when {
                event.session && state.seen + 1 >= PROVEN_TICKS -> Step(State.Proven(state.share))
                event.session -> Step(State.Unproven(state.share, seen = state.seen + 1))
                state.missed + 1 >= UNPROVEN_MISSES -> release()
                else -> Step(State.Unproven(state.share, missed = state.missed + 1))
            }
        }
        is State.Proven -> when (event) {
            is Event.MacOn -> change(state, state.share, event.share) { state.copy(share = it) }
            is Event.Checked -> checked(state, state.share, event.ok) { state.copy(share = it) }
            Event.MacOff -> release()
            is Event.Started, Event.Stopped -> Step(state)
            Event.WentOff -> Step(State.Off, listOf(Action.STOP_CLOCK, Action.WIFI_BACK))
            is Event.Tick -> when {
                event.session -> Step(State.Proven(state.share))
                state.missed + 1 >= PROVEN_MISSES -> release()
                else -> Step(state.copy(missed = state.missed + 1))
            }
        }
        is State.Borrowed -> when (event) {
            is Event.MacOn -> when (event.share) {
                HotspotShare.MOBILE -> Step(state, listOf(Action.SEND_NETWORK))
                HotspotShare.WIFI ->
                    Step(State.Off, listOf(Action.STOP_CLOCK, Action.SEND_NETWORK, Action.WIFI_BACK))
            }
            Event.MacOff -> release()
            Event.WentOff -> Step(State.Off, listOf(Action.STOP_CLOCK, Action.WIFI_BACK))
            is Event.Tick -> when {
                event.session -> Step(State.Borrowed())
                state.missed + 1 >= PROVEN_MISSES -> Step(State.Off, listOf(Action.STOP_CLOCK, Action.WIFI_BACK))
                else -> Step(State.Borrowed(state.missed + 1))
            }
            is Event.Checked, is Event.Started, Event.Stopped -> Step(state)
        }
        is State.Stopping -> when (event) {
            // Mobile data is checked, and the network sent, once the radio is down.
            is Event.MacOn -> Step(
                State.Stopping(event.share),
                if (event.share == HotspotShare.WIFI) listOf(Action.SEND_NETWORK) else emptyList(),
            )
            Event.MacOff -> Step(State.Stopping())
            Event.Stopped -> when (state.next) {
                null -> Step(State.Off, listOf(Action.WIFI_BACK))
                HotspotShare.WIFI -> Step(State.Starting(state.next), begin(state.next))
                HotspotShare.MOBILE -> ask(state.next)
            }
            is Event.Checked, is Event.Started, Event.WentOff, is Event.Tick -> Step(state)
        }
    }

    private val Event.MacOn.wantsMobileInstead get() = share == HotspotShare.MOBILE && sharing == HotspotShare.WIFI

    private fun begin(share: HotspotShare) = listOf(wifi(share), Action.START_CLOCK, Action.START)

    /** Mobile data is proven before the Wi-Fi goes off and takes the Mac's session with it. */
    private fun ask(share: HotspotShare) = when (share) {
        HotspotShare.WIFI -> send(share)
        HotspotShare.MOBILE -> Step(State.Checking(), listOf(Action.CHECK))
    }

    /** The network goes out first: the rest may end this session. */
    private fun send(share: HotspotShare) = Step(State.Starting(share), listOf(Action.SEND_NETWORK) + begin(share))

    private fun change(state: State, from: HotspotShare, to: HotspotShare, with: (HotspotShare) -> State) = when {
        from == to -> Step(state, listOf(Action.SEND_NETWORK))
        to == HotspotShare.MOBILE -> Step(state, listOf(Action.CHECK))
        else -> Step(with(to), listOf(Action.SEND_NETWORK, wifi(to)))
    }

    private fun checked(state: State, share: HotspotShare, ok: Boolean, with: (HotspotShare) -> State) = when {
        share == HotspotShare.MOBILE -> Step(state)
        ok -> Step(with(HotspotShare.MOBILE), listOf(Action.SEND_NETWORK, wifi(HotspotShare.MOBILE)))
        else -> Step(state, listOf(Action.NO_INTERNET))
    }

    private fun wifi(share: HotspotShare) = when (share) {
        HotspotShare.WIFI -> Action.WIFI_BACK
        HotspotShare.MOBILE -> Action.WIFI_OFF
    }

    private fun release() = Step(State.Stopping(), listOf(Action.STOP_CLOCK, Action.STOP))

    /** What Contigua makes the hotspot share; null when it holds none. */
    fun share(state: State): HotspotShare? = when (state) {
        is State.Starting -> state.share
        is State.Borrowed -> HotspotShare.MOBILE
        is State.Unproven -> state.share
        is State.Proven -> state.share
        State.Off, is State.Checking, is State.Stopping -> null
    }

    fun token(state: State): String = when (state) {
        State.Off -> "off"
        is State.Checking -> "checking"
        is State.Starting -> "starting ${state.share.wire}"
        is State.Unproven -> "unproven ${state.share.wire}"
        is State.Proven -> "proven ${state.share.wire}"
        is State.Borrowed -> "borrowed"
        is State.Stopping -> "stopping"
    }
}

/**
 * Runs [HotspotMachine] for the whole service, not one session: the hotspot
 * outlives the session that asked for it. Every step runs on one thread, so a
 * session's request never waits for the radio.
 */
class HotspotControl(
    private val platform: HotspotPlatform,
    /** Whether an authenticated Mac session is up now. */
    private val sessionUp: () -> Boolean,
    private val log: (String) -> Unit = {},
    private val clock: ScheduledExecutorService = Executors.newSingleThreadScheduledExecutor { task ->
        Thread(task, "contigua-hotspot").apply { isDaemon = true }
    },
) : AutoCloseable {

    /** Where the answer to a Mac's request goes. */
    interface Reply {
        fun network(network: HotspotNetwork)
        fun refused()
        /** Mobile data does not reach the internet; the phone changed nothing. */
        fun noInternet()
    }

    @Volatile private var state: HotspotMachine.State = HotspotMachine.State.Off
    private var reply: Reply? = null
    private var checkId = 0
    private var startId = 0
    private var stopId = 0
    private var ticking: ScheduledFuture<*>? = null
    private var watch: AutoCloseable? = null
    private val watchers = CopyOnWriteArrayList<() -> Unit>()

    init {
        post { platform.recover() }
    }

    /** Null on a phone that cannot run a hotspot. */
    fun status(): HotspotStatus? = runCatching { platform.isOn()?.let(::status) }.getOrNull()

    /** [on] as the platform's listener has it, which can be ahead of its own state. */
    private fun status(on: Boolean): HotspotStatus? = runCatching {
        val mobile = platform.mobileData()
        val shares = HotspotShare.entries.filter {
            if (it == HotspotShare.WIFI) platform.sharesWifi() else mobile == MobileData.READY
        }
        HotspotStatus(on, if (on) HotspotMachine.share(state) ?: actualShare() else null, shares, mobile)
    }.getOrNull()

    /** Android shares the connection the phone is on. */
    private fun actualShare() = if (platform.onWifi()) HotspotShare.WIFI else HotspotShare.MOBILE

    fun request(on: Boolean, share: HotspotShare?, reply: Reply) = post {
        // The newest request decides: an earlier one's check no longer counts.
        checkId++
        if (!on || share == null) {
            this.reply = null
            dispatch(HotspotMachine.Event.MacOff)
            return@post
        }
        val status = status()
        val sharing = status?.share
        // Nothing starts that the Mac could not join, or that this phone cannot share.
        if (platform.saved() == null || (share !in status?.shares.orEmpty() && share != sharing)) {
            log("hotspot: ${share.wire} not possible; refused")
            reply.refused()
            return@post
        }
        this.reply = reply
        dispatch(HotspotMachine.Event.MacOn(share, sharing))
    }

    /** One session's view of the hotspot, for its `state` stream. */
    fun start(onChange: (HotspotStatus) -> Unit): AutoCloseable {
        val tell = { status()?.let(onChange) ?: Unit }
        watchers.add(tell)
        val platformWatch = platform.listen { on -> status(on)?.let(onChange) }
        // Mobile data and signal change with no event a shell process is sent.
        val poll = runCatching {
            clock.scheduleWithFixedDelay({ runCatching(tell) }, POLL_SECONDS, POLL_SECONDS, TimeUnit.SECONDS)
        }.getOrNull()
        return AutoCloseable {
            poll?.cancel(false)
            watchers.remove(tell)
            platformWatch?.close()
        }
    }

    /** The server is going away: nothing Contigua started, or switched off, is left that way. */
    override fun close() {
        val stopped = CountDownLatch(1)
        post {
            if (state == HotspotMachine.State.Off) return@post stopped.countDown()
            perform(HotspotMachine.Action.STOP_CLOCK)
            if (state is HotspotMachine.State.Borrowed) {
                state = HotspotMachine.State.Off
                platform.wifiBack()
                platform.remember(false)
                return@post stopped.countDown()
            }
            checkId++
            stopId++
            startId++
            state = HotspotMachine.State.Off
            platform.stop {
                platform.wifiBack()
                platform.remember(false)
                stopped.countDown()
            }
        }
        // The process may exit right after this.
        runCatching { stopped.await(CLOSE_SECONDS, TimeUnit.SECONDS) }
        clock.shutdown()
    }

    private fun post(block: () -> Unit) {
        runCatching {
            clock.execute { runCatching(block).onFailure { log("hotspot: ${it.javaClass.simpleName}") } }
        }
    }

    private fun dispatch(event: HotspotMachine.Event) {
        val before = state
        val step = HotspotMachine.step(before, event)
        state = step.state
        val from = HotspotMachine.token(before)
        val to = HotspotMachine.token(step.state)
        if (from != to) log("hotspot: $from -> $to")
        step.actions.forEach(::perform)
        if (step.state == HotspotMachine.State.Off && before != HotspotMachine.State.Off) platform.remember(false)
        if (HotspotMachine.share(before) != HotspotMachine.share(step.state)) watchers.forEach { it() }
    }

    private fun perform(action: HotspotMachine.Action) {
        when (action) {
            HotspotMachine.Action.CHECK -> {
                val id = ++checkId
                platform.checkInternet { ok ->
                    post {
                        if (id != checkId) return@post
                        // The person's own went off meanwhile: this one is Contigua's to start.
                        val gone = state == HotspotMachine.State.Checking(own = true) && platform.isOn() != true
                        dispatch(
                            if (ok && gone) HotspotMachine.Event.MacOn(HotspotShare.MOBILE, null)
                            else HotspotMachine.Event.Checked(ok),
                        )
                    }
                }
            }
            HotspotMachine.Action.NO_INTERNET -> reply?.noInternet()
            HotspotMachine.Action.SEND_NETWORK -> platform.saved()?.let { reply?.network(it) }
            HotspotMachine.Action.WIFI_OFF -> if (!platform.wifiOff()) log("hotspot: wifi stayed on")
            HotspotMachine.Action.WIFI_BACK -> platform.wifiBack()
            HotspotMachine.Action.START -> {
                platform.remember(true)
                // A start that was taken back can still be answered later, after
                // the next one went out: only the newest one's answer counts.
                val id = ++startId
                platform.start { ok ->
                    post { if (id == startId) dispatch(HotspotMachine.Event.Started(ok)) }
                }
            }
            HotspotMachine.Action.STOP -> {
                val id = ++stopId
                platform.stop { post { if (id == stopId) dispatch(HotspotMachine.Event.Stopped) } }
            }
            HotspotMachine.Action.REFUSE -> {
                reply?.refused()
                reply = null
            }
            HotspotMachine.Action.START_CLOCK -> {
                perform(HotspotMachine.Action.STOP_CLOCK)
                // A new listener first hears the current state, which can still be
                // off: only an off after an on ends the hold.
                var seenOn = false
                watch = platform.listen { on ->
                    post {
                        if (on) seenOn = true else if (seenOn) dispatch(HotspotMachine.Event.WentOff)
                    }
                }
                ticking = clock.scheduleWithFixedDelay(
                    { runCatching { dispatch(HotspotMachine.Event.Tick(sessionUp())) } },
                    HotspotMachine.TICK_SECONDS, HotspotMachine.TICK_SECONDS, TimeUnit.SECONDS,
                )
            }
            HotspotMachine.Action.STOP_CLOCK -> {
                ticking?.cancel(false)
                ticking = null
                watch?.let { runCatching { it.close() } }
                watch = null
            }
        }
    }

    private companion object {
        const val CLOSE_SECONDS = 5L
        const val POLL_SECONDS = 15L
    }
}
