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
        ensureChannel()
        val notification = buildNotification(reason)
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

    private fun buildNotification(reason: String): Notification {
        val text = when (reason) {
            REASON_SYNC -> "Syncing catalog with Peer"
            REASON_FILL -> "Filling cache from Peer"
            else -> "On Wi‑Fi — Peer available"
        }
        val exitIntent = Intent(this, TunebagOnlineService::class.java).apply {
            action = ACTION_EXIT
        }
        val exitPending = PendingIntent.getService(
            this,
            0,
            exitIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("Tunebag")
            .setContentText(text)
            .setSmallIcon(android.R.drawable.ic_menu_share)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .addAction(0, "Exit", exitPending)
            .build()
    }

    companion object {
        const val CHANNEL_ID = "dev.tunebag.online"
        const val NOTIFICATION_ID = 13013
        const val EXTRA_REASON = "reason"
        const val REASON_ONLINE = "online"
        const val REASON_FILL = "fill"
        const val REASON_SYNC = "sync"
        const val ACTION_EXIT = "dev.tunebag.shell.ONLINE_EXIT"
        const val ACTION_USER_EXITED = "dev.tunebag.shell.ONLINE_USER_EXITED"

        fun start(context: Context, reason: String) {
            val intent = Intent(context, TunebagOnlineService::class.java).apply {
                putExtra(EXTRA_REASON, reason)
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
