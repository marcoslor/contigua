package app.contigua.app

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.text.format.DateUtils
import android.util.Log
import app.contigua.server.failureClasses
import java.time.Instant
import java.time.ZoneId

/**
 * The platform side of the master gate's machine (docs/specs/phone-app.md
 * PHONE-27, PHONE-28, PHONE-29). Every writer of Allow connections sends its
 * event here; [ConnectionsMachine] decides and this object performs: the two
 * stored values, the one resume alarm, and the publish that tells the shell
 * service, the advertisement, the ongoing notification, the home and the
 * Quick Settings tile. It keeps no state of its own: [Prefs] is the state.
 */
object ConnectionsControl {

    private const val TAG = "ContiguaApp"
    private const val REQUEST_RESUME = 29

    /** The gate as the stored values say. */
    fun state(ctx: Context): ConnectionsState =
        ConnectionsState.read(Prefs.isAllowConnections(ctx), Prefs.connectionsOffUntil(ctx))

    /** Step the machine with [event] and perform what it returns; the new state. */
    @Synchronized
    fun send(ctx: Context, event: ConnectionsEvent): ConnectionsState {
        val app = ctx.applicationContext ?: ctx
        val from = state(app)
        val step = ConnectionsMachine.step(from, event)
        if (step.actions.isNotEmpty()) {
            // Closed tokens only: never the pause's time (PHONE-29).
            Log.i(TAG, "connections: ${from.describe()} --${event.describe()}--> ${step.state.describe()}") // log-ok: closed tokens
        }
        for (action in step.actions) {
            when (action) {
                is ConnectionsAction.Store -> Prefs.setConnections(app, action.allowConnections, action.offUntilMs)
                is ConnectionsAction.ArmResume -> armResume(app, action.atMs)
                ConnectionsAction.CancelResume -> cancelResume(app)
                ConnectionsAction.Publish -> publish(app)
            }
        }
        return step.state
    }

    /** The resume check: the alarm, the app's resume, a service or tile start, a boot. */
    fun checkDue(ctx: Context): ConnectionsState = send(ctx, ConnectionsEvent.Due(System.currentTimeMillis()))

    /** Pause for [length] from now, in the phone's own time zone. */
    fun pause(ctx: Context, length: PauseLength): ConnectionsState {
        val now = System.currentTimeMillis()
        return send(ctx, ConnectionsEvent.Pause(ConnectionsMachine.pauseEnd(length, now, ZoneId.systemDefault()), now))
    }

    /**
     * Push both gates to a bound shell service. A daemon that does not know
     * the gates must not keep serving, so a failed push stops its server.
     */
    fun pushGates(ctx: Context) {
        SetupListener.applyGates()
        val svc = ShizukuClient.current() ?: return
        runCatching { svc.setGates(Prefs.isAllowConnections(ctx), Prefs.isAllowPairings(ctx)) }
            .onFailure { e ->
                Log.i(TAG, "connections: setGates failed: ${failureClasses(e)}") // log-ok: class names only
                runCatching { svc.stopServer() }
            }
    }

    private fun publish(ctx: Context) {
        pushGates(ctx)
        // A running service fixes the advertisement and the ongoing notification.
        DeckForegroundService.gatesChanged(ctx)
        DeckState.notifyChanged()
        ConnectionsTileService.requestUpdate(ctx)
        // SHARE-22: also when no service runs to hear the change.
        ShareShortcuts.update(ctx)
    }

    private fun resumeIntent(ctx: Context): PendingIntent = PendingIntent.getBroadcast(
        ctx,
        REQUEST_RESUME,
        Intent(ctx, ConnectionsResumeReceiver::class.java).setAction(ConnectionsResumeReceiver.ACTION_RESUME),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    /**
     * One inexact alarm, allowed while idle: no exact-alarm permission. It may
     * land a few minutes late in Doze; the resume, start and boot checks are
     * the net under it.
     */
    private fun armResume(ctx: Context, atMs: Long) {
        val alarms = ctx.getSystemService(AlarmManager::class.java) ?: return
        runCatching { alarms.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, atMs, resumeIntent(ctx)) }
            .onFailure { Log.i(TAG, "connections: arm failed: ${failureClasses(it)}") } // log-ok: class names only
    }

    private fun cancelResume(ctx: Context) {
        val alarms = ctx.getSystemService(AlarmManager::class.java) ?: return
        runCatching { alarms.cancel(resumeIntent(ctx)) }
    }
}

/**
 * The pause's end (PHONE-29). Not exported: only the app's own alarm reaches
 * it. The machine decides; a broadcast that comes early only re-arms.
 */
class ConnectionsResumeReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_RESUME) return
        ConnectionsControl.checkDue(context)
    }

    companion object {
        const val ACTION_RESUME = "app.contigua.action.CONNECTIONS_RESUME"
    }
}

/**
 * "Back on at <time>" (PHONE-29): the time alone on the same day, the weekday
 * and the time otherwise, in the phone's own format and zone.
 */
fun formatResumeTime(ctx: Context, untilMs: Long, nowMs: Long = System.currentTimeMillis()): String {
    val zone = ZoneId.systemDefault()
    val sameDay = Instant.ofEpochMilli(untilMs).atZone(zone).toLocalDate() ==
        Instant.ofEpochMilli(nowMs).atZone(zone).toLocalDate()
    val flags = if (sameDay) {
        DateUtils.FORMAT_SHOW_TIME
    } else {
        DateUtils.FORMAT_SHOW_TIME or DateUtils.FORMAT_SHOW_WEEKDAY or DateUtils.FORMAT_ABBREV_WEEKDAY
    }
    return DateUtils.formatDateTime(ctx, untilMs, flags)
}
