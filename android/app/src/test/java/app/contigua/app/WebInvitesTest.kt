package app.contigua.app

import android.app.Application
import android.content.Intent
import android.net.Uri
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import app.contigua.e2ee.PhoneIdentity
import app.contigua.web.WebInvites
import app.contigua.web.WebNotice
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import java.security.cert.CertificateFactory
import java.security.cert.X509Certificate

/** From the camera's link to the deck (WEB-2), and what the phone keeps of a browser (WEB-9, WEB-14, WEB-15). */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class WebInvitesTest {
    private val ctx: Application = ApplicationProvider.getApplicationContext()
    private val link = "https://web.contigua.app/p#k=${"A".repeat(22)}"
    private fun open(uri: String = link) = WebInvites.open(ctx, Intent(Intent.ACTION_VIEW, Uri.parse(uri)))
    private fun started(): List<String?> = generateSequence { shadowOf(ctx).nextStartedService }.map { it.action }.toList()

    @Before
    fun clean() {
        Prefs.setAllowConnections(ctx, true)
        Prefs.setAllowPairings(ctx, true)
        DeckState.serviceRunning = false
        DeckState.web = null
        started()
    }

    @After
    fun tearDown() {
        WebInvites.dismiss(ctx)
        clean()
        for (mac in Prefs.paired(ctx)) Prefs.forget(ctx, mac.clientId)
        DeckState.paired = emptyList()
        DeckState.connected = emptyList()
    }

    @Test
    fun `WEB-2 a scan goes to the deck once`() {
        open()
        assertEquals(WebNotice.CONNECTING, DeckState.web)
        assertEquals(listOf(DeckForegroundService.ACTION_INVITE), started())
        assertNotNull(WebInvites.take())
        assertNull(WebInvites.take())
    }

    @Test
    fun `WEB-2 the camera's link opens this app and any other text does nothing`() {
        val found = ctx.packageManager.queryIntentActivities(
            Intent(Intent.ACTION_VIEW, Uri.parse(link)).addCategory(Intent.CATEGORY_BROWSABLE).setPackage(ctx.packageName), 0,
        )
        // Beside "Open on Mac", which takes any link and verifies none.
        assertTrue(found.any { it.activityInfo.name == MainActivity::class.java.name })
        open("https://web.contigua.app/p#k=short")
        WebInvites.open(ctx, Intent(Intent.ACTION_MAIN))
        assertNull(DeckState.web)
        assertTrue(started().isEmpty())
    }

    @Test
    fun `WEB-2 while a switch says no nothing is sent, and turning it on goes on with the scan`() {
        Prefs.setAllowConnections(ctx, false)
        Prefs.setAllowPairings(ctx, false)
        open()
        assertEquals(WebNotice.CONNECTIONS_OFF, DeckState.web)
        WebInvites.turnOn(ctx)
        assertTrue(Prefs.isAllowConnections(ctx))
        assertEquals(WebNotice.PAIRINGS_OFF, DeckState.web)
        assertTrue(started().isEmpty())
        WebInvites.turnOn(ctx)
        assertTrue(Prefs.isAllowPairings(ctx))
        assertEquals(WebNotice.CONNECTING, DeckState.web)
        assertEquals(listOf(DeckForegroundService.ACTION_INVITE), started())
    }

    @Test
    fun `WEB-2 cancel reaches a deck that is already at it`() {
        open()
        WebInvites.take()
        started()
        DeckState.serviceRunning = true
        WebInvites.dismiss(ctx)
        assertNull(DeckState.web)
        assertEquals(listOf(DeckForegroundService.ACTION_INVITE), started())
        assertNull("nothing held means cancel", WebInvites.take())
    }

    @Test
    fun `WEB-9 WEB-14 WEB-15 a browser is kept beside the Macs with its key, and takes no shares`() {
        val key = "ab".repeat(32)
        Prefs.addPaired(ctx, Prefs.PairedMac("mac", "Studio", "aa".repeat(32)))
        Prefs.addPaired(ctx, Prefs.PairedMac("web", "Firefox on Linux", "bb".repeat(32), 0, key))
        Prefs.setTemporary(ctx, "bb".repeat(32))
        val (web, macs) = Prefs.paired(ctx).partition { it.isBrowser }
        assertEquals(listOf(key to true), web.map { it.webKey to it.temporary })
        assertEquals(listOf(null to false), macs.map { it.webKey to it.temporary })
        assertEquals("the server's own list says nothing of keys", false, key in Prefs.serviceStateJson(ctx))

        DeckState.paired = Prefs.paired(ctx)
        DeckState.connected = listOf(ConnectedMac("web", "Firefox on Linux"), ConnectedMac("mac", "Studio"))
        assertEquals(listOf("mac"), DeckState.shareTargets.map { it.clientId })
    }

    @Test
    fun `WEB-5 browsers see one certificate that says nothing of the phone, until every computer is forgotten`() {
        val first = PhoneIdentity.forBrowsers(ctx)
        assertEquals(first, PhoneIdentity.forBrowsers(ctx))
        assertNotEquals(PhoneIdentity.ensure(ctx).keyP8, first.keyP8)
        assertEquals("the phone's own stays", PhoneIdentity.ensure(ctx), PhoneIdentity.load(ctx))
        val cert = CertificateFactory.getInstance("X.509").generateCertificate(PhoneIdentity.der(first.certPem).inputStream()) as X509Certificate
        assertEquals("CN=WebRTC", cert.subjectX500Principal.name)
        Prefs.forgetAll(ctx)
        assertNotEquals(first, PhoneIdentity.forBrowsers(ctx))
    }

    @Test
    fun `WEB-10 what each browser was told, and its box, are kept until they are taken away`() {
        val card = Prefs.ToldCard("ab".repeat(32), "0011223344556677", 5)
        Prefs.setToldCards(ctx) { it + ("bb".repeat(32) to card) }
        assertEquals(mapOf("bb".repeat(32) to card), Prefs.toldCards(ctx))
        Prefs.setToldCards(ctx) { it - "bb".repeat(32) }
        assertTrue(Prefs.toldCards(ctx).isEmpty())
    }
}
