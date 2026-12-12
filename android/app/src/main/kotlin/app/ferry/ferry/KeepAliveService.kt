package app.ferry.ferry

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log

/**
 * Keeps Ferry's process running while it is off screen.
 *
 * Without a foreground service, Android caches an app soon after it leaves
 * the screen and then freezes it (Android 11+) or cuts its network (Doze,
 * app standby). Sessions stop answering pings, the other device drops them
 * after 20 s, and transfers stop. The Flutter engine (and so all of Ferry's
 * networking) lives in this process, so a foreground service is enough: no
 * work moves here.
 *
 * Dart decides when it runs (lib/platform/background.dart): while a paired
 * device is connected, files are moving, or the web server is on.
 * Type connectedDevice: Ferry talks to the user's other devices over the
 * local network. Its prerequisite (Android 14+) is met by
 * CHANGE_WIFI_MULTICAST_STATE in the manifest.
 */
class KeepAliveService : Service() {
    companion object {
        private const val TAG = "ferry"
        private const val CHANNEL_ID = "ferry-background"
        private const val NOTIFICATION_ID = 4711
        const val EXTRA_TITLE = "title"
        const val EXTRA_TEXT = "text"

        @Volatile
        var running = false
            private set

        /** Changes what the notification says, without restarting anything. */
        fun update(context: Context, title: String, text: String) {
            if (!running) return
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(NOTIFICATION_ID, build(context, title, text))
        }

        private fun build(context: Context, title: String, text: String): Notification {
            ensureChannel(context)
            val open = context.packageManager.getLaunchIntentForPackage(context.packageName)
            val tap = PendingIntent.getActivity(
                context, 0, open,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context).setPriority(Notification.PRIORITY_LOW)
            }
            b.setSmallIcon(R.drawable.ic_stat_ferry)
                .setContentTitle(title)
                .setContentText(text)
                .setContentIntent(tap)
                .setOngoing(true)
                .setShowWhen(false)
                .setOnlyAlertOnce(true)
                .setCategory(Notification.CATEGORY_SERVICE)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                b.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
            }
            return b.build()
        }

        private fun ensureChannel(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val nm = context.getSystemService(NotificationManager::class.java)
            if (nm.getNotificationChannel(CHANNEL_ID) != null) return
            val channel = NotificationChannel(CHANNEL_ID, "Background connection", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Shown while Ferry stays connected to your devices, moves files, or runs Web share with the app closed."
                setShowBadge(false)
            }
            nm.createNotificationChannel(channel)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "Ferry"
        val text = intent?.getStringExtra(EXTRA_TEXT) ?: ""
        try {
            val n = build(this, title, text)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
            } else {
                startForeground(NOTIFICATION_ID, n)
            }
            running = true
        } catch (e: Exception) {
            // For example ForegroundServiceStartNotAllowedException when the
            // app is already in the background. Stop cleanly instead of
            // letting the system crash the app for a missing startForeground.
            Log.w(TAG, "Background service could not start: $e")
            running = false
            stopSelf()
        }
        // Without the Flutter engine there is nothing to keep alive, so the
        // system must not restart this service on its own.
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        running = false
        super.onDestroy()
    }
}
