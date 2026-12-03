package app.contigua.app

import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/**
 * [SHARE-15] "Send to Mac" finishes before the send ends: a failure leaves one
 * low-importance notification on the "Connection status" channel that opens
 * Contigua, and the next share that reaches the Mac takes it away.
 */
@RunWith(AndroidJUnit4::class)
@Config(sdk = [34])
class ShareNoticeTest {

    private val ctx: Application = ApplicationProvider.getApplicationContext()
    private val manager: NotificationManager = ctx.getSystemService(NotificationManager::class.java)

    @Before
    fun clean() {
        manager.cancelAll()
    }

    private fun posted(): Notification? = shadowOf(manager).getNotification(ShareNotice.NOTIFICATION_ID)

    @Test
    fun `a failed share leaves a low-importance notification that opens Contigua`() {
        ShareNotice.failed(ctx, "No Mac connected")

        val notification = posted()
        assertNotNull("the failure must stay in the shade", notification)
        assertEquals(DeckForegroundService.CHANNEL_ONGOING, notification!!.channelId)
        assertEquals("Couldn't send to your Mac", notification.extras.getCharSequence(Notification.EXTRA_TITLE).toString())
        assertEquals("No Mac connected", notification.extras.getCharSequence(Notification.EXTRA_TEXT).toString())
        assertNotNull("tapping it opens Contigua", notification.contentIntent)
        assertEquals(
            MainActivity::class.java.name,
            shadowOf(notification.contentIntent).savedIntent.component?.className,
        )
        assertTrue("it goes away when tapped", notification.flags and Notification.FLAG_AUTO_CANCEL != 0)
        val channel = manager.getNotificationChannel(DeckForegroundService.CHANNEL_ONGOING)
        assertEquals(NotificationManager.IMPORTANCE_LOW, channel.importance)
    }

    @Test
    fun `the next share that reaches the Mac cancels the failure`() {
        ShareNotice.failed(ctx, "No Mac connected")
        assertNotNull(posted())

        ShareNotice.succeeded(ctx)

        assertNull(posted())
    }

    @Test
    fun `a second failure replaces the first instead of stacking`() {
        ShareNotice.failed(ctx, "No Mac connected")
        ShareNotice.failed(ctx, "Start Shizuku to send to your Mac.")

        assertEquals(1, shadowOf(manager).allNotifications.size)
        assertEquals(
            "Start Shizuku to send to your Mac.",
            posted()!!.extras.getCharSequence(Notification.EXTRA_TEXT).toString(),
        )
    }
}
