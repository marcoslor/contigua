package app.contigua.app

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.core.app.NotificationCompat
import app.contigua.R

/**
 * SHARE-15: "Send to Mac" finishes its activity before the send ends, so a
 * toast is the only word a failure gets. The failure also leaves one
 * low-importance notification on the "Connection status" channel; tapping it
 * opens Contigua, and the next share that reaches the Mac cancels it.
 */
object ShareNotice {
    /** Beside the ongoing (1) and pairing (2) notifications and the ring (42). */
    const val NOTIFICATION_ID = 5

    fun failed(context: Context, text: String) {
        val manager = context.getSystemService(NotificationManager::class.java) ?: return
        // The service creates the channel; a share can come first after an update.
        runCatching {
            manager.createNotificationChannel(
                NotificationChannel(
                    DeckForegroundService.CHANNEL_ONGOING,
                    context.getString(R.string.channel_ongoing),
                    NotificationManager.IMPORTANCE_LOW,
                ),
            )
        }
        val open = PendingIntent.getActivity(
            context,
            REQUEST_OPEN,
            Intent(context, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val notification = NotificationCompat.Builder(context, DeckForegroundService.CHANNEL_ONGOING)
            .setSmallIcon(R.drawable.ic_deck)
            .setContentTitle(ShareIntent.FAILED_TITLE)
            .setContentText(text)
            .setContentIntent(open)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_ERROR)
            .build()
        runCatching { manager.notify(NOTIFICATION_ID, notification) }
    }

    /** A share reached the Mac: the last failure is no longer news. */
    fun succeeded(context: Context) {
        runCatching { context.getSystemService(NotificationManager::class.java)?.cancel(NOTIFICATION_ID) }
    }

    /** Distinct from the service's own PendingIntent request codes (0, 3, pairing hashes). */
    private const val REQUEST_OPEN = 7
}
