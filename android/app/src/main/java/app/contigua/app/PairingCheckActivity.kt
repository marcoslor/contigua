package app.contigua.app

import android.app.Activity
import android.app.KeyguardManager
import android.content.Context
import android.content.Intent
import android.hardware.biometrics.BiometricManager.Authenticators
import android.hardware.biometrics.BiometricPrompt
import android.os.Bundle
import android.os.CancellationSignal
import app.contigua.R

/**
 * What Allow opens, on the pairing card and in the notification (PAIR-42): the
 * system's own fingerprint or PIN prompt over whatever is in front, with
 * nothing of ours to see. It shows over the lock screen and leaves the phone
 * locked. Only this activity asks the service to allow, and the service does
 * so only once [PairingDesk] says the check passed.
 */
class PairingCheckActivity : Activity() {

    private var requestId = ""
    private var prompt: CancellationSignal? = null
    private var follows = false
    private val follower: () -> Unit = { runOnUiThread(::follow) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        begin(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // A second tap on Allow while the prompt is up changes nothing.
        if (intent.getStringExtra(DeckForegroundService.EXTRA_REQUEST_ID) != requestId) begin(intent)
    }

    private fun begin(intent: Intent) {
        requestId = intent.getStringExtra(DeckForegroundService.EXTRA_REQUEST_ID).orEmpty()
        PairingDesk.on(requestId, PairingCheckEvent.Allow(getSystemService(KeyguardManager::class.java).isDeviceSecure))
    }

    override fun onResume() {
        super.onResume()
        // The system shows its prompt only for what is in front.
        if (follows) return follow()
        follows = true
        DeckState.addListener(follower)
    }

    /** The desk's state decides: ask, answer, or be gone. */
    private fun follow() {
        if (isFinishing) return
        when (PairingDesk.state(requestId)) {
            PairingCheckState.CHECKING -> if (prompt == null) ask()
            PairingCheckState.ALLOWED -> {
                startService(
                    Intent(this, DeckForegroundService::class.java)
                        .setAction(DeckForegroundService.ACTION_ALLOW)
                        .putExtra(DeckForegroundService.EXTRA_REQUEST_ID, requestId),
                )
                finish()
            }
            PairingCheckState.ASKING, PairingCheckState.DENIED, PairingCheckState.ENDED -> finish()
        }
    }

    private fun ask() {
        val signal = CancellationSignal().also { prompt = it }
        val asked = requestId
        val done = { passed: Boolean ->
            PairingDesk.on(asked, if (passed) PairingCheckEvent.Passed else PairingCheckEvent.NotPassed)
            follow()
        }
        val pending = DeckState.pending?.takeIf { it.requestId == asked } ?: return done(false)
        // A prompt that cannot be shown is a check that did not pass.
        runCatching { check(this, pending, signal, done) }.onFailure { done(false) }
    }

    override fun onStop() {
        super.onStop()
        if (!isFinishing) finish()
    }

    override fun onDestroy() {
        DeckState.removeListener(follower)
        prompt?.cancel()
        // Left without an answer: the request is still open for the next Allow.
        PairingDesk.on(requestId, PairingCheckEvent.NotPassed)
        super.onDestroy()
    }

    companion object {
        /** The system's prompt; a test puts its own in place. */
        internal var check: (Activity, DeckState.PendingPairing, CancellationSignal, (Boolean) -> Unit) -> Unit = ::systemCheck

        internal fun intent(context: Context, requestId: String): Intent =
            Intent(context, PairingCheckActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION)
                .putExtra(DeckForegroundService.EXTRA_REQUEST_ID, requestId)
    }
}

private fun systemCheck(
    activity: Activity,
    pending: DeckState.PendingPairing,
    signal: CancellationSignal,
    done: (Boolean) -> Unit,
) {
    BiometricPrompt.Builder(activity)
        .setTitle(activity.getString(R.string.pairing_title, pending.macName))
        .setSubtitle(activity.getString(R.string.pairing_text, formatPairingCode(pending.code)))
        .setAllowedAuthenticators(Authenticators.BIOMETRIC_STRONG or Authenticators.DEVICE_CREDENTIAL)
        .build()
        .authenticate(
            signal,
            activity.mainExecutor,
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(result: BiometricPrompt.AuthenticationResult?) = done(true)

                // Cancelled, locked out or unavailable. One finger that does not
                // match is not this: the prompt stays up for another try.
                override fun onAuthenticationError(errorCode: Int, errString: CharSequence?) = done(false)
            },
        )
}
