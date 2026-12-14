package dev.tunebag.shell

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
import androidx.core.app.NotificationCompat

/**
 * connectedDevice FGS: keep Peer listener + transfers alive on unmetered Wi‑Fi
 * without playback (shell-dogfood ticket 13). Replaces fill-only dataSync FGS.
 * Notification **Exit** (not Stop — that word is for playback).
 */
class TunebagOnlineService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_EXIT) {
            sendBroadcast(Intent(ACTION_USER_EXITED).setPackage(packageName))
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        val reason = intent?.getStringExtra(EXTRA_REASON) ?: REASON_ONLINE
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "Tunebag"
        val text = intent?.getStringExtra(EXTRA_TEXT) ?: defaultText(reason)
        val hasProgress = intent?.hasExtra(EXTRA_PROGRESS) == true
        val progress = intent?.getIntExtra(EXTRA_PROGRESS, -1) ?: -1
        val max = intent?.getIntExtra(EXTRA_MAX, 0) ?: 0
        ensureChannel()
        val notification = buildNotification(
            title = title,
            text = text,
            hasProgress = hasProgress,
            progress = progress,
            max = max,
        )
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE,
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        return START_STICKY
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return
        }
        val manager = getSystemService(NotificationManager::class.java) ?: return
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Tunebag on Wi‑Fi",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "Keep Peer online for sync and cache fill"
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(
        title: String,
        text: String,
        hasProgress: Boolean,
        progress: Int,
        max: Int,
    ): Notification {
        val exitIntent = Intent(this, TunebagOnlineService::class.java).apply {
            action = ACTION_EXIT
        }
        val exitPending = PendingIntent.getService(
            this,
            0,
            exitIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(title)
            .setContentText(text)
            .setSmallIcon(android.R.drawable.ic_menu_share)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .addAction(0, "Exit", exitPending)
        if (hasProgress) {
            if (max <= 0 || progress < 0) {
                builder.setProgress(0, 0, true)
            } else {
                builder.setProgress(max, progress.coerceIn(0, max), false)
            }
        } else {
            builder.setProgress(0, 0, false)
        }
        return builder.build()
    }

    companion object {
        const val CHANNEL_ID = "dev.tunebag.online"
        const val NOTIFICATION_ID = 13013
        const val EXTRA_REASON = "reason"
        const val EXTRA_TITLE = "title"
        const val EXTRA_TEXT = "text"
        const val EXTRA_PROGRESS = "progress"
        const val EXTRA_MAX = "max"
        const val REASON_ONLINE = "online"
        const val REASON_FILL = "fill"
        const val REASON_SYNC = "sync"
        const val ACTION_EXIT = "dev.tunebag.shell.ONLINE_EXIT"
        const val ACTION_USER_EXITED = "dev.tunebag.shell.ONLINE_USER_EXITED"

        fun defaultText(reason: String): String = when (reason) {
            REASON_SYNC -> "Syncing catalog with Peer"
            REASON_FILL -> "Downloading"
            else -> "No peers paired"
        }

        fun start(
            context: Context,
            reason: String,
            title: String? = null,
            text: String? = null,
            progress: Int? = null,
            max: Int? = null,
        ) {
            val intent = Intent(context, TunebagOnlineService::class.java).apply {
                putExtra(EXTRA_REASON, reason)
                putExtra(EXTRA_TITLE, title ?: "Tunebag")
                putExtra(EXTRA_TEXT, text ?: defaultText(reason))
                if (progress != null && max != null) {
                    putExtra(EXTRA_PROGRESS, progress)
                    putExtra(EXTRA_MAX, max)
                }
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, TunebagOnlineService::class.java))
        }
    }
}
