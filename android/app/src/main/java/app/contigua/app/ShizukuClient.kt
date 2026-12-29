package app.contigua.app

import android.content.ComponentName
import android.content.Context
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.Process
import android.os.RemoteException
import android.util.Log
import app.contigua.BuildConfig
import app.contigua.IDeckService
import app.contigua.server.DeckService
import app.contigua.server.RouteResult
import rikka.shizuku.Shizuku
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/**
 * The app process's single binding to the shell user service, driven by the
 * [ShellBinding] machine (docs/specs/phone-app.md PHONE-20).
 *
 * Shizuku's server can die and come back at any time: on a non-rooted phone it
 * runs from wireless debugging, so losing that connection takes the server and
 * the user service with it (the person's 10-28 report). The machine is told
 * about every binder arrival and death, so the service is bound again by
 * itself; nothing here waits for a tap.
 *
 * Shizuku's bookkeeping is unhappy with repeated bind/unbind churn, so every
 * bind goes through the machine's bounded round.
 *
 * Issue #287: the service Shizuku binds ([shimService]) is asked where the
 * session is served before it is Ready. At UID 2000 it is the service; a root
 * Shizuku's service hands over its UID-2000 child, whose binder arrives through
 * [ShellAdoptProvider] and becomes [service]. A live shim is reused for the
 * next route instead of binding again.
 */
object ShizukuClient {

    private const val TAG = "ContiguaApp"

    private val main = Handler(Looper.getMainLooper())
    private var machine = ShellBinding()
    private var context: Context? = null
    private var listening = false

    /** The service Shizuku bound: the one that serves, or a root shim. */
    @Volatile private var shimService: IDeckService? = null

    /** The service that serves: the bound one itself, or the shim's shell child. */
    @Volatile private var service: IDeckService? = null

    /** The adopted child's binder while it serves; its death is watched. */
    @Volatile private var activeChildBinder: IBinder? = null

    /** Bumped by every route, every loss and every exit from Routing, so a late route answer is dropped. */
    private val routeGeneration = AtomicInteger(0)

    /** One route at a time, off the main thread: `routeShell` blocks for seconds. */
    private val routeExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "contigua-route").apply { isDaemon = true }
    }

    private val childDeath = object : IBinder.DeathRecipient {
        override fun binderDied() = Unit

        override fun binderDied(who: IBinder) {
            main.post {
                if (who !== activeChildBinder) return@post
                Log.i(TAG, "shell child binder died") // log-ok: closed tokens
                lost()
                send(ShellEvent.ServiceDied)
            }
        }
    }
    private val pending = CopyOnWriteArrayList<(IDeckService?) -> Unit>()

    /** An automatic restart that [restartWaitsFor] held back; main thread only. */
    private var owedRestart: ShellAction.RestartSelf? = null
    private val listeners = CopyOnWriteArrayList<(IDeckService?) -> Unit>()

    private val bindTimeout = Runnable { send(ShellEvent.BindTimedOut) }
    private val retryTick = Runnable { send(ShellEvent.RetryTick) }

    private val binderReceived = Shizuku.OnBinderReceivedListener { send(ShellEvent.BinderReceived) }
    private val binderDead = Shizuku.OnBinderDeadListener {
        // A server that comes back (root to adb, say) runs a new user
        // service: the old shim is never routed again.
        shimService = null
        lost()
        send(ShellEvent.BinderDead)
    }

    /** The binding machine's state token, for Export diagnostics (PHONE-25). */
    fun stateToken(): String = machine.state.describe().diagnosticsToken()

    /** The bound service, or null. */
    fun current(): IDeckService? = service

    /** Whether Shizuku's binder is with this process right now. */
    fun hasBinder(): Boolean = runCatching { Shizuku.pingBinder() }.getOrDefault(false)

    /**
     * Whether Contigua may use Shizuku: true granted, false denied, null when
     * Shizuku cannot answer (no binder, or not attached yet). Shizuku keeps a
     * grant across a server restart, so "cannot answer" must never be read as
     * "denied": that is what asked the person to allow Contigua again after
     * their server came back.
     */
    fun permission(): Boolean? = try {
        when {
            !hasBinder() -> null
            // A server too old to gate per app cannot be granted at all.
            Shizuku.isPreV11() -> false
            else -> Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
        }
    } catch (e: Throwable) {
        Log.i(TAG, "shizuku permission unreadable: ${e.javaClass.simpleName}") // log-ok: class only
        null
    }

    fun addListener(listener: (IDeckService?) -> Unit) {
        listeners.add(listener)
        service?.let { listener(it) }
    }

    fun removeListener(listener: (IDeckService?) -> Unit) {
        listeners.remove(listener)
    }

    /**
     * Start (or continue) the binding for this process. Called by the foreground
     * service when it starts and by anything that needs the shell service now.
     */
    fun attach(context: Context) {
        this.context = context.applicationContext
        if (!listening) {
            listening = true
            if (Prefs.isShellRestartedForBinder(this.context!!)) {
                Log.i(TAG, "shell restart: restarted for binder") // log-ok: closed tokens
            }
            // Sticky: a binder that arrived before this process asked for it is
            // replayed, so an app started while Shizuku runs binds at once.
            runCatching { Shizuku.addBinderReceivedListenerSticky(binderReceived) }
            runCatching { Shizuku.addBinderDeadListener(binderDead) }
        }
        // The sticky listener covers a binder that is already here; this covers
        // a listener registration that never landed (a Shizuku build that does
        // not replay) without binding on a timer.
        if (machine.state is ShellState.NoBinder) {
            if (hasBinder()) send(ShellEvent.BinderReceived) else send(ShellEvent.Started)
        }
    }

    /** Stop listening: the deck is not serving, so nothing may be bound. */
    fun detach() {
        if (!listening) return
        listening = false
        runCatching { Shizuku.removeBinderReceivedListener(binderReceived) }
        runCatching { Shizuku.removeBinderDeadListener(binderDead) }
        main.removeCallbacks(bindTimeout)
        main.removeCallbacks(retryTick)
        owedRestart = null
        machine = ShellBinding()
        publish(moved = false)
        lost()
        shimService = null
        context = null
    }

    /** Bind the user service if needed, then invoke [callback] with it (null on failure). */
    fun ensureBound(context: Context, callback: ((IDeckService?) -> Unit)? = null) {
        attach(context)
        val bound = service
        if (bound != null) {
            callback?.invoke(bound)
            return
        }
        if (callback != null) pending.add(callback)
        when (machine.state) {
            // A caller asking now is the person's Try again or a component
            // that needs the service: a fresh bounded round.
            is ShellState.Failed, is ShellState.WaitingRetry, is ShellState.NeedsPermission ->
                send(ShellEvent.RetryRequested)
            is ShellState.NoBinder ->
                if (hasBinder()) send(ShellEvent.BinderReceived)
            is ShellState.Binding, is ShellState.Routing, ShellState.Ready -> Unit
        }
        // The machine is the answer. A state that cannot bind now (no binder,
        // permission missing, the round is over) cannot answer these callers
        // later either, so they hear "no" instead of waiting for nothing.
        when (machine.state) {
            is ShellState.NoBinder, is ShellState.NeedsPermission, is ShellState.Failed -> failPending()
            is ShellState.Binding, is ShellState.Routing, is ShellState.WaitingRetry, ShellState.Ready -> Unit
        }
    }

    /**
     * The person is back on Contigua's screen: a permission given in Shizuku's
     * own app sends no word here, so ask (PHONE-20).
     */
    fun recheckPermission() {
        if (listening && machine.state is ShellState.NeedsPermission) send(ShellEvent.RetryRequested)
    }

    /**
     * The person's Try again: when the binder answers but every bind times out,
     * another round in this process loses the same way, so restart our own
     * process and let Shizuku's server push a binder to the new pid (PHONE-23).
     * Otherwise ask for a round as before.
     */
    fun retry() {
        if (!listening) return
        when (val state = machine.state) {
            // A root Shizuku that could not reach the shell user is not cured
            // by a new pid: route again instead (issue #287).
            is ShellState.Failed ->
                send(
                    when {
                        state.reason.isRootDropFailure() -> ShellEvent.RetryRequested
                        hasBinder() -> ShellEvent.RestartRequested
                        else -> ShellEvent.RetryRequested
                    },
                )
            else -> send(ShellEvent.RetryRequested)
        }
    }

    // ---- the machine's driver ------------------------------------------

    private fun send(event: ShellEvent) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            main.post { send(event) }
            return
        }
        val from = machine.state
        val actions = machine.transition(event)
        // A timeout, a death or a failure ended the route: its answer is late.
        if (leavesRouting(from, machine.state)) routeGeneration.incrementAndGet()
        // Closed state/reason tokens only: no text, no names, no device data.
        Log.i(TAG, "shell binding: ${from.describe()} --${event.describe()}--> ${machine.state.describe()}") // log-ok: closed tokens
        DiagnosticsLog.record("shell", from.describe().diagnosticsToken(), event.describe().diagnosticsToken(),
            machine.state.describe().diagnosticsToken())
        publish(moved = from != machine.state)
        for (action in actions) perform(action)
    }

    private fun perform(action: ShellAction) {
        when (action) {
            ShellAction.CheckPermission -> send(permissionEvent())
            ShellAction.BindService -> bind()
            ShellAction.RouteShell -> route()
            ShellAction.ProbeBinder -> probeBinder()
            is ShellAction.ArmTimeout -> {
                main.removeCallbacks(bindTimeout)
                main.postDelayed(bindTimeout, action.ms)
            }
            ShellAction.CancelTimers -> {
                main.removeCallbacks(bindTimeout)
                main.removeCallbacks(retryTick)
            }
            is ShellAction.WaitThenRetry -> {
                main.removeCallbacks(retryTick)
                main.postDelayed(retryTick, action.ms)
            }
            ShellAction.ReportReady -> onReady()
            is ShellAction.ReportFailure -> {
                Log.i(TAG, "shell service gave up: ${action.failure.describe()}") // log-ok: closed reason token
                failPending()
            }
            is ShellAction.RestartSelf -> restartSelf(action)
        }
    }

    /**
     * Re-ask for the binder. A sticky re-add replays a binder Shizuku already
     * pushed (the one case a lost registration can fix); a ping is the same
     * answer without the listener. A live server never pushes twice to the same
     * pid (Shizuku's BinderSender remembers it), so this cannot adopt a
     * surviving server on its own — the 60 s step restarts our pid for that.
     */
    private fun probeBinder() {
        runCatching { Shizuku.removeBinderReceivedListener(binderReceived) }
        runCatching { Shizuku.addBinderReceivedListenerSticky(binderReceived) }
        send(if (hasBinder()) ShellEvent.BinderReceived else ShellEvent.BinderAbsent)
    }

    /**
     * Restart only this app's process: Shizuku and its server are never touched
     * (PHONE-23). An automatic restart (a lost binder, or a round that fails on
     * the 60 s step) happens once per episode (the pref survives the restart
     * and is cleared on Ready); a tap is consent, so
     * it skips that bound but still never loops. With the background switch off
     * the service is not sticky, so killing the process would leave the app
     * dead: decline.
     */
    private fun restartSelf(action: ShellAction.RestartSelf) {
        val ctx = context ?: return declineRestart(action.reason, "no_context")
        if (!Prefs.isEnabled(ctx) || !DeckState.serviceRunning) {
            return declineRestart(action.reason, "keep_off")
        }
        if (action.bounded && Prefs.isShellRestartedForBinder(ctx)) {
            return declineRestart(action.reason, "already_restarted")
        }
        restartWaitsFor(action.bounded, DeckState.pairingOnApp, DeckState.onScreen)?.let { why ->
            owedRestart = action
            return declineRestart(action.reason, why)
        }
        Prefs.setShellRestartedForBinder(ctx, true)
        Log.i(TAG, "shell restart: ${action.reason.describe()} --restart--> process") // log-ok: closed tokens
        Process.killProcess(Process.myPid())
    }

    /** What an automatic restart waited for is over: do it now, unless the service came meanwhile. */
    fun restartIfOwed() {
        main.post {
            val owed = owedRestart ?: return@post
            owedRestart = null
            when (machine.state) {
                is ShellState.NoBinder, is ShellState.Failed -> restartSelf(owed)
                else -> Unit
            }
        }
    }

    private fun declineRestart(reason: ShellFailure, why: String) {
        Log.i(TAG, "shell restart: ${reason.describe()} --restart declined($why)--> waiting") // log-ok: closed tokens
    }

    /**
     * Tell the card when the binding is failed, with the closed reason token,
     * and everyone who shows what setup needs that the binding [moved] (PAIR-40).
     */
    private fun publish(moved: Boolean) {
        val reason = (machine.state as? ShellState.Failed)?.reason
        val changed = DeckState.shellFailure != reason
        DeckState.shellFailure = reason
        if (changed || moved) DeckState.notifyChanged()
    }

    private fun permissionEvent(): ShellEvent = when (permission()) {
        true -> ShellEvent.PermissionGranted
        false -> ShellEvent.PermissionDenied
        // No binder to ask: the binder listener decides when to try again.
        null -> ShellEvent.BinderDead
    }

    private fun bind() {
        // A shim that is still alive is the same service: route it again
        // instead of churning Shizuku's bind (a shell child died, issue #287).
        val shim = shimService
        if (shim != null && runCatching { shim.asBinder().isBinderAlive }.getOrDefault(false)) {
            // Posted, not sent: the rest of this transition's actions (the
            // bind timeout) must run first, or they would replace the route's
            // timeout that BindSucceeded arms.
            main.post { if (shimService === shim) send(ShellEvent.BindSucceeded) }
            return
        }
        shimService = null
        val ctx = context ?: run {
            send(ShellEvent.BindFailed(ShellFailure(ShellFailure.BIND_FAILED, "NoContext")))
            return
        }
        if (!hasBinder()) {
            send(ShellEvent.BindFailed(ShellFailure(ShellFailure.BINDER_DEAD)))
            return
        }
        val args = Shizuku.UserServiceArgs(ComponentName(ctx, DeckService::class.java))
            .daemon(true)
            .version(BuildConfig.VERSION_CODE)
            .processNameSuffix("contigua")
            .tag("contigua")
        val connection = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
                main.post {
                    // Not serving yet: Routing decides who serves.
                    shimService = IDeckService.Stub.asInterface(binder)
                    send(ShellEvent.BindSucceeded)
                }
            }

            override fun onServiceDisconnected(name: ComponentName?) {
                main.post {
                    shimService = null
                    lost()
                    send(ShellEvent.ServiceDied)
                }
            }
        }
        try {
            Shizuku.bindUserService(args, connection)
        } catch (e: Throwable) {
            send(ShellEvent.BindFailed(ShellFailure(ShellFailure.BIND_FAILED, e.javaClass.simpleName)))
        }
    }

    /**
     * `routeShell` on the bound service, off the main thread (issue #287). The
     * nonce lives only in this process, the call and the shim's stdin pipe;
     * it is never logged. A generation bumped by a newer route or a loss drops
     * this answer.
     */
    private fun route() {
        val generation = routeGeneration.incrementAndGet()
        routeExecutor.execute {
            if (routeGeneration.get() != generation) return@execute
            val shim = shimService ?: run {
                main.post { if (routeGeneration.get() == generation) send(ShellEvent.ServiceDied) }
                return@execute
            }
            val nonce = ShellAdoption.Default.begin()
            val rc = try {
                shim.routeShell(nonce)
            } catch (e: RemoteException) {
                ShellAdoption.Default.cancel(nonce)
                Log.i(TAG, "shell route: call failed ${e.javaClass.simpleName}") // log-ok: class only
                main.post {
                    if (routeGeneration.get() != generation) return@post
                    shimService = null
                    send(ShellEvent.ServiceDied)
                }
                return@execute
            } catch (e: RuntimeException) {
                ShellAdoption.Default.cancel(nonce)
                Log.i(TAG, "shell route: refused ${e.javaClass.simpleName}") // log-ok: class only
                routeFailed(generation, ShellFailure(ShellFailure.SHELL_NOT_ADOPTED, e.javaClass.simpleName))
                return@execute
            }
            Log.i(TAG, "shell route: ${RouteResult.describe(rc)}") // log-ok: closed tokens
            when (rc) {
                RouteResult.SELF -> {
                    ShellAdoption.Default.cancel(nonce)
                    main.post {
                        val landing = routeLanding(routeGeneration.get() == generation, machine.state, binderAlive = true)
                        if (landing != RouteLanding.ACCEPT) return@post
                        service = shim
                        send(ShellEvent.RouteSucceeded)
                    }
                }
                RouteResult.ADOPTED -> adopt(nonce, generation)
                else -> {
                    ShellAdoption.Default.cancel(nonce)
                    routeFailed(generation, ShellFailure(routeFailureToken(rc)))
                }
            }
        }
    }

    /** The child's binder, once, under this route's nonce; it must be a DeckService. */
    private fun adopt(nonce: String, generation: Int) {
        val binder = ShellAdoption.Default.takeAdopted(nonce)
        val usable = binder != null &&
            runCatching { binder.interfaceDescriptor == IDeckService.DESCRIPTOR }.getOrDefault(false) &&
            runCatching { binder.linkToDeath(childDeath, 0) }.isSuccess
        if (binder == null || !usable) {
            routeFailed(generation, ShellFailure(ShellFailure.SHELL_NOT_ADOPTED))
            return
        }
        main.post {
            val alive = runCatching { binder.isBinderAlive }.getOrDefault(false)
            when (routeLanding(routeGeneration.get() == generation, machine.state, alive)) {
                RouteLanding.DROP -> {
                    runCatching { binder.unlinkToDeath(childDeath, 0) }
                    return@post
                }
                RouteLanding.DIED -> {
                    runCatching { binder.unlinkToDeath(childDeath, 0) }
                    Log.i(TAG, "shell route: adopted binder dead") // log-ok: closed tokens
                    send(ShellEvent.ServiceDied)
                    return@post
                }
                RouteLanding.ACCEPT -> Unit
            }
            activeChildBinder = binder
            service = IDeckService.Stub.asInterface(binder)
            send(ShellEvent.RouteSucceeded)
        }
    }

    private fun routeFailed(generation: Int, failure: ShellFailure) {
        main.post { if (routeGeneration.get() == generation) send(ShellEvent.RouteFailed(failure)) }
    }

    private fun routeFailureToken(rc: Int): String = when (rc) {
        RouteResult.NO_SU -> ShellFailure.SHELL_NO_SU
        RouteResult.SU_REFUSED -> ShellFailure.SHELL_SU_REFUSED
        RouteResult.WRONG_UID -> ShellFailure.SHELL_WRONG_UID
        RouteResult.TIMEOUT -> ShellFailure.SHELL_ROUTE_TIMEOUT
        // NOT_ADOPTED, NO_APK and an answer this build does not know: worth
        // another try in the round.
        else -> ShellFailure.SHELL_NOT_ADOPTED
    }

    private fun onReady() {
        val bound = service ?: return
        owedRestart = null
        // Ready ends the episode: the next loss or failed ladder may restart once.
        context?.let { Prefs.setShellRestartedForBinder(it, false) }
        for (callback in pending.toList()) callback(bound)
        pending.clear()
        for (listener in listeners.toList()) listener(bound)
        startDeckIfNobodyServes()
    }

    /**
     * ISS-42: a process can bind the shell service with no foreground service
     * in it (the notification listener's bind is enough). Ready then has no
     * listener to push the pairings, and every Mac is refused until the app is
     * tapped. This starts the deck; the deck's own attach is still the only
     * path that calls [DeckForegroundService.onServiceReady].
     */
    private fun startDeckIfNobodyServes() {
        val ctx = context ?: return
        if (!startsDeckWhenReady(Prefs.isEnabled(ctx), DeckState.serviceRunning)) return
        Log.i(TAG, "deck start: Ready --start-deck--> Starting") // log-ok: closed tokens
        runCatching { DeckForegroundService.start(ctx) }
            .onFailure { Log.i(TAG, "deck start: start refused ${it.javaClass.simpleName}") } // log-ok: class only
    }

    /** The binding is gone: answer the waiting callers and the UI. */
    private fun lost() {
        activeChildBinder?.let { runCatching { it.unlinkToDeath(childDeath, 0) } }
        activeChildBinder = null
        routeGeneration.incrementAndGet()
        service = null
        failPending()
        for (listener in listeners.toList()) listener(null)
    }

    private fun failPending() {
        for (callback in pending.toList()) callback(null)
        pending.clear()
    }
}
