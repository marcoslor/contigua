package app.contigua.app

import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import app.contigua.ui.DeckApp
import app.contigua.ui.DeckViewModel
import app.contigua.ui.theme.ContiguaTheme
import app.contigua.ui.theme.warmGrain
import app.contigua.web.WebInvites

/** Compose host for onboarding and home. */
class MainActivity : ComponentActivity() {

    private lateinit var deck: DeckViewModel

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        warmGrain()
        enableEdgeToEdge()
        deck = DeckViewModel(application)
        // A restored screen has the same intent, and its invitation was used.
        if (savedInstanceState == null) WebInvites.open(this, intent)
        setContent {
            ContiguaTheme {
                DeckApp(deck)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        WebInvites.open(this, intent)
    }

    override fun onStart() {
        super.onStart()
        DeckState.onScreen = true
    }

    override fun onStop() {
        DeckState.onScreen = false
        super.onStop()
        ShizukuClient.restartIfOwed()
    }

    override fun onResume() {
        super.onResume()
        // PHONE-29: a pause whose alarm has not landed yet ends on sight.
        ConnectionsControl.checkDue(this)
        // Returning from the battery or permissions screen changes what the
        // app can honestly say: re-read it instead of keeping a stale line.
        if (::deck.isInitialized) deck.refresh()
        // PHONE-26: a phone that gave up advertising (or is between retries)
        // tries again the moment the person looks at it.
        DeckForegroundService.readvertise(this)
    }
}
