package app.contigua.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.core.content.ContextCompat
import app.contigua.ui.theme.ContiguaTheme

/**
 * The lock-screen face of `phone.ring` (docs/PROTOCOL.md "Ring"): one big Stop
 * over a black screen. [RingController] owns the sound and the timeout; this
 * activity only stops it and closes when the ring ends, so a phone that never
 * shows it still rings.
 *
 * It shows over the lock screen it was asked on and turns the screen on; it
 * never unlocks the phone or changes anything about the lock screen (PHONE-13,
 * PHONE-14).
 */
class RingActivity : ComponentActivity() {

    private val endedReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) = finishAndRemoveTask()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // The person may have locked the phone since the Mac asked.
        setShowWhenLocked(true)
        setTurnScreenOn(true)
        val macName = intent?.getStringExtra(RingController.EXTRA_MAC_NAME)
        setContent {
            // The face has its own high-contrast palette on black; the theme
            // only supplies the Material 3 type scale (PHONE-14, PHONE-15).
            ContiguaTheme {
                RingScreen(
                    macName = macName,
                    onStop = {
                        RingController.stop(this)
                        finishAndRemoveTask()
                    },
                )
            }
        }
        ContextCompat.registerReceiver(
            this,
            endedReceiver,
            IntentFilter(RingController.ACTION_ENDED),
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
    }

    override fun onDestroy() {
        runCatching { unregisterReceiver(endedReceiver) }
        super.onDestroy()
    }
}
