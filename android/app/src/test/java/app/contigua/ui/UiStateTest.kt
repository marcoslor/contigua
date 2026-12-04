package app.contigua.ui

import app.contigua.app.Prefs
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class UiStateTest {

    private val readyInput = StatusInput(
        enabled = true,
        shizukuRunning = true,
        shizukuGranted = true,
        port = 4711,
        connectedMac = null,
    )

    @Test
    fun `running server with nothing connected is ready`() {
        assertEquals(DeckStatus(StatusState.READY, AttentionKind.NONE), mapStatus(readyInput))
    }

    @Test
    fun `a connected Mac wins over ready`() {
        val status = mapStatus(readyInput.copy(connectedMac = "Studio Mac"))
        assertEquals(DeckStatus(StatusState.CONNECTED, AttentionKind.NONE), status)
    }

    @Test
    fun `a refused Mac version shows the update sentence until a session succeeds`() {
        val status = mapStatus(readyInput.copy(versionSentence = "Update Contigua on this Mac."))
        assertEquals(DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.VERSION), status)
        val connected = mapStatus(
            readyInput.copy(connectedMac = "Studio Mac", versionSentence = null),
        )
        assertEquals(DeckStatus(StatusState.CONNECTED, AttentionKind.NONE), connected)
    }

    /// RR-13: two Macs, one of them not updated. The connected one owns the
    /// card; the other's refused hello must not replace it with the sentence.
    @Test
    fun `a connected Mac wins over another Macs version sentence`() {
        val status = mapStatus(
            readyInput.copy(
                connectedMac = "Studio Mac",
                versionSentence = "Update Contigua on this Mac.",
            ),
        )
        assertEquals(DeckStatus(StatusState.CONNECTED, AttentionKind.NONE), status)
    }

    @Test
    fun `connections off needs attention with the turn-on action`() {
        val status = mapStatus(readyInput.copy(allowConnections = false))
        assertEquals(DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.CONNECTIONS_OFF), status)
    }

    /// PAIR-6/M8: a prompt waiting while POST_NOTIFICATIONS is denied cannot
    /// show its notification; the home names the permission as the fix.
    @Test
    fun `a pairing prompt with notifications denied needs attention with allow`() {
        val status = mapStatus(readyInput.copy(pairNotifyMissing = true))
        assertEquals(DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.PAIR_NOTIFY), status)
    }

    @Test
    fun `a granted notification permission leaves the pairing prompt alone`() {
        assertEquals(DeckStatus(StatusState.READY, AttentionKind.NONE), mapStatus(readyInput))
    }

    @Test
    fun `background off is ready and informational, not a warning`() {
        // Off only means "stops when the task is swiped away"; it is not a
        // connection problem, so the card must not warn or offer a fix.
        val status = mapStatus(readyInput.copy(enabled = false))
        assertEquals(StatusState.READY, status.state)
        assertEquals(AttentionKind.NONE, status.attention)
    }

    @Test
    fun `PHONE-29 a pause is connections off and carries its end`() {
        val status = mapStatus(readyInput.copy(allowConnections = false, connectionsPausedUntil = 42L))
        assertEquals(
            DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.CONNECTIONS_OFF, pausedUntilMs = 42L),
            status,
        )
        // A connected Mac cannot outrank it: a pause drops the session.
        assertEquals(
            AttentionKind.CONNECTIONS_OFF,
            mapStatus(readyInput.copy(allowConnections = false, connectionsPausedUntil = 42L, connectedMac = "Studio Mac")).attention,
        )
    }

    @Test
    fun `connections off outranks the background switch`() {
        val status = mapStatus(readyInput.copy(enabled = false, allowConnections = false))
        assertEquals(AttentionKind.CONNECTIONS_OFF, status.attention)
    }

    @Test
    fun `shizuku not running needs attention`() {
        val status = mapStatus(readyInput.copy(shizukuRunning = false))
        assertEquals(DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.SHIZUKU_NOT_RUNNING), status)
    }

    @Test
    fun `shizuku permission missing needs attention`() {
        val status = mapStatus(readyInput.copy(shizukuGranted = false))
        assertEquals(DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.SHIZUKU_PERMISSION), status)
    }

    @Test
    fun `enabled with everything healthy but no port is an error with retry`() {
        assertEquals(
            DeckStatus(StatusState.ERROR, AttentionKind.RETRY),
            mapStatus(readyInput.copy(port = -1)),
        )
    }

    @Test
    fun `a missing notification grant while the Mac asked needs attention`() {
        // The phone's own switch is gone: the Mac's opt-in plus the listener
        // grant is the whole gate (docs/design/notify.md).
        val status = mapStatus(readyInput.copy(connectedMac = "Studio Mac", notifyNoAccess = true))
        assertEquals(DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.NOTIFY_ACCESS), status)
    }

    @Test
    fun `no attention for notification access once the Mac is not asking`() {
        assertEquals(AttentionKind.NONE, mapStatus(readyInput.copy(notifyNoAccess = false)).attention)
    }

    @Test
    fun `a broken shizuku outranks a notification grant`() {
        val status = mapStatus(readyInput.copy(shizukuGranted = false, notifyNoAccess = true))
        assertEquals(AttentionKind.SHIZUKU_PERMISSION, status.attention)
    }

    @Test
    fun `connections off outranks a broken shizuku`() {
        val status = mapStatus(StatusInput(false, false, false, -1, null, allowConnections = false))
        assertEquals(AttentionKind.CONNECTIONS_OFF, status.attention)
    }

    @Test
    fun `a shell helper that stops answering needs attention with retry`() {
        // ISS-100: the binder answers, but every bind times out and the round is
        // over. The card names the real problem instead of "Couldn't start".
        val status = mapStatus(readyInput.copy(port = 0, shellNotAnswering = true))
        assertEquals(
            DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.SHELL_NOT_ANSWERING),
            status,
        )
    }

    @Test
    fun `a dead shell helper outranks a notification grant`() {
        val status = mapStatus(
            readyInput.copy(port = 0, shellNotAnswering = true, notifyNoAccess = true),
        )
        assertEquals(AttentionKind.SHELL_NOT_ANSWERING, status.attention)
    }

    @Test
    fun `a root shizuku that cannot reach the shell user needs attention with open shizuku`() {
        // Issue #287: the card names root Shizuku and its fix instead of
        // "Couldn't start".
        val status = mapStatus(readyInput.copy(port = 0, shellRootFailed = true))
        assertEquals(
            DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.SHIZUKU_ROOT_FAILED),
            status,
        )
    }

    @Test
    fun `a root shizuku failure outranks a notification grant and a pairing prompt`() {
        val status = mapStatus(
            readyInput.copy(port = 0, shellRootFailed = true, notifyNoAccess = true, pairNotifyMissing = true),
        )
        assertEquals(AttentionKind.SHIZUKU_ROOT_FAILED, status.attention)
        assertEquals(
            AttentionKind.SHIZUKU_ROOT_FAILED,
            mapStatus(readyInput.copy(shellRootFailed = true, connectedMac = "Studio Mac")).attention,
        )
    }

    @Test
    fun `a broken shizuku and connections off outrank a root shizuku failure`() {
        assertEquals(
            AttentionKind.CONNECTIONS_OFF,
            mapStatus(readyInput.copy(allowConnections = false, shellRootFailed = true)).attention,
        )
        assertEquals(
            AttentionKind.SHIZUKU_NOT_RUNNING,
            mapStatus(readyInput.copy(shizukuRunning = false, shellRootFailed = true)).attention,
        )
        assertEquals(
            AttentionKind.SHIZUKU_PERMISSION,
            mapStatus(readyInput.copy(shizukuGranted = false, shellRootFailed = true)).attention,
        )
        // A bind round that times out is named first: it is the earlier failure.
        assertEquals(
            AttentionKind.SHELL_NOT_ANSWERING,
            mapStatus(readyInput.copy(shellNotAnswering = true, shellRootFailed = true)).attention,
        )
    }

    @Test
    fun `shizuku row follows installed, running, granted order`() {
        assertEquals(ShizukuUiState.NOT_INSTALLED, shizukuUiState(installed = false, running = false, granted = false))
        assertEquals(ShizukuUiState.NOT_RUNNING, shizukuUiState(installed = true, running = false, granted = false))
        assertEquals(ShizukuUiState.PERMISSION_NEEDED, shizukuUiState(installed = true, running = true, granted = false))
        assertEquals(ShizukuUiState.READY, shizukuUiState(installed = true, running = true, granted = true))
    }

    @Test
    fun `welcome never auto-advances`() {
        val input = OnboardingInput(true, true, true, true, 3)
        assertFalse(isOnboardingComplete(OnboardingStep.WELCOME, input))
    }

    @Test
    fun `shizuku step needs running and granted`() {
        assertFalse(isOnboardingComplete(OnboardingStep.SHIZUKU, OnboardingInput(true, false, false, false, 0)))
        assertTrue(isOnboardingComplete(OnboardingStep.SHIZUKU, OnboardingInput(true, true, false, false, 0)))
    }

    /**
     * [PHONE-11] [PHONE-19]: the notification grant is the step; the background
     * switch is an offer (docs/UX.md "Android app", step 3) and must never
     * block it, or a person who declines it is trapped on the step forever.
     */
    @Test
    fun `notifications step completes on the grant and not on the background offer`() {
        // No grant: the step waits, whatever the background switch says.
        assertFalse(isOnboardingComplete(OnboardingStep.NOTIFICATIONS, OnboardingInput(false, false, false, false, 0)))
        assertFalse(
            isOnboardingComplete(
                OnboardingStep.NOTIFICATIONS,
                OnboardingInput(false, false, false, true, 0, batteryExempt = true),
            ),
        )
        // Granted with the background offer declined (OFF): complete.
        assertTrue(
            isOnboardingComplete(
                OnboardingStep.NOTIFICATIONS,
                OnboardingInput(false, false, true, false, 0, batteryExempt = false),
            ),
        )
        // Granted with the switch ON but still battery-restricted: complete, and
        // the row still says the exemption is missing (PHONE-19).
        assertTrue(
            isOnboardingComplete(
                OnboardingStep.NOTIFICATIONS,
                OnboardingInput(false, false, true, true, 0, batteryExempt = false),
            ),
        )
        assertTrue(
            isOnboardingComplete(
                OnboardingStep.NOTIFICATIONS,
                OnboardingInput(false, false, true, true, 0, batteryExempt = true),
            ),
        )
    }

    @Test
    fun `pair step completes on the first pairing`() {
        assertFalse(isOnboardingComplete(OnboardingStep.PAIR, OnboardingInput(false, false, false, false, 0)))
        assertTrue(isOnboardingComplete(OnboardingStep.PAIR, OnboardingInput(false, false, false, false, 1)))
    }

    @Test
    fun `only the live client's paired row is connected`() {
        val rows = listOf(
            PairedMacUi("a", "Alpha", 10),
            PairedMacUi("b", "Beta", 20),
        )
        val live = pairedRows(rows, "b")
        assertEquals(listOf("b", "a"), live.map { it.clientId })
        assertEquals(listOf(true, false), live.map { it.connected })
        assertEquals(rows.map { false }, pairedRows(rows, null).map { it.connected })
    }

    @Test
    fun `keep running is off until the pref is on`() {
        assertEquals(KeepRunningState.OFF, keepRunningState(enabled = false, exempt = false))
        assertEquals(KeepRunningState.OFF, keepRunningState(enabled = false, exempt = true))
    }

    @Test
    fun `keep running on without the exemption says the restriction is still there`() {
        assertEquals(KeepRunningState.ON_RESTRICTED, keepRunningState(enabled = true, exempt = false))
    }

    @Test
    fun `keep running on with the exemption is the settled state`() {
        assertEquals(KeepRunningState.ON_EXEMPT, keepRunningState(enabled = true, exempt = true))
    }

    @Test
    fun `a session start or end stamps only that Mac`() {
        val macs = listOf(
            Prefs.PairedMac("a", "Alpha", "f".repeat(64), 10),
            Prefs.PairedMac("b", "Beta", "e".repeat(64), 20),
        )
        val after = Prefs.stamped(macs, "a", 99)
        assertEquals(99L, after.first { it.clientId == "a" }.lastConnected)
        assertEquals(20L, after.first { it.clientId == "b" }.lastConnected)
    }

    @Test
    fun `the relative-time ticker wakes on the next whole minute`() {
        val now = 1_700_000_030_000L
        assertEquals(10_000L, nextRelativeTick(now) - now)
        assertEquals(0L, nextRelativeTick(now) % RELATIVE_TICK_MS)
        assertEquals(60_000L, nextRelativeTick(0L))
    }

    /** [PHONE-1] [PHONE-26] a registration that gave up is not "Visible to Macs". */
    @Test
    fun `an advertisement that gave up needs attention with try again`() {
        val status = mapStatus(readyInput.copy(notVisible = true))
        assertEquals(DeckStatus(StatusState.NEEDS_ATTENTION, AttentionKind.NOT_VISIBLE), status)
    }

    /** [PHONE-1] a connected Mac does not need the advertisement. */
    @Test
    fun `a connected Mac wins over not visible`() {
        val status = mapStatus(readyInput.copy(connectedMac = "Studio Mac", notVisible = true))
        assertEquals(DeckStatus(StatusState.CONNECTED, AttentionKind.NONE), status)
    }

    /** [PHONE-1] not visible outranks the background-off Ready, which would claim nothing is wrong. */
    @Test
    fun `not visible outranks background off and ranks below a pairing prompt`() {
        assertEquals(
            AttentionKind.NOT_VISIBLE,
            mapStatus(readyInput.copy(enabled = false, notVisible = true)).attention,
        )
        assertEquals(
            AttentionKind.PAIR_NOTIFY,
            mapStatus(readyInput.copy(pairNotifyMissing = true, notVisible = true)).attention,
        )
        assertEquals(
            AttentionKind.CONNECTIONS_OFF,
            mapStatus(readyInput.copy(allowConnections = false, notVisible = true)).attention,
        )
    }

    /** [PHONE-31] "Share open webpage" starts off and never moves the status card. */
    @Test
    fun `share open webpage defaults off and leaves the card alone`() {
        assertFalse(DeckUiState().allowPageRead)
        val on = DeckUiState(allowPageRead = true, status = mapStatus(readyInput))
        assertEquals(DeckStatus(StatusState.READY, AttentionKind.NONE), on.status)
    }
}
