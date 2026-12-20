package com.example.zymo_call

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

/**
 * Runs while a call is in progress. Android cuts the microphone and camera
 * of an app that is in the background, and may freeze it, unless the app has
 * a foreground service of type microphone/camera. With this service the call
 * keeps going when the user switches to another app (for example the
 * gallery). Shows an ongoing "Call in progress" notification; tapping it
 * brings the call back.
 */
class CallService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val isVideo = intent?.getBooleanExtra(EXTRA_VIDEO, false) ?: false
        createChannel()
        val open = PendingIntent.getActivity(
            this,
            1,
            Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val notification: Notification = Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Zymo Call")
            .setContentText(if (isVideo) "Video call in progress. Tap to return." else "Call in progress. Tap to return.")
            .setContentIntent(open)
            .setOngoing(true)
            .setUsesChronometer(true)
            .setCategory(Notification.CATEGORY_CALL)
            .build()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                var type = ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                if (isVideo) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_CAMERA
                try {
                    startForeground(NOTIFICATION_ID, notification, type)
                } catch (_: SecurityException) {
                    // No camera permission (e.g. a voice call): microphone only.
                    startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
                }
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (_: Exception) {
            stopSelf()
        }
        return START_NOT_STICKY
    }

    // Swiped away from recent apps: the call is gone with the app.
    override fun onTaskRemoved(rootIntent: Intent?) {
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    private fun createChannel() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(CHANNEL_ID) == null) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Call in progress",
                NotificationManager.IMPORTANCE_LOW,
            )
            channel.description = "Shown during a call so it keeps going while you use other apps."
            channel.setShowBadge(false)
            nm.createNotificationChannel(channel)
        }
    }

    companion object {
        private const val CHANNEL_ID = "zymo_ongoing_call"
        private const val NOTIFICATION_ID = 4712
        private const val EXTRA_VIDEO = "video"

        fun start(context: Context, isVideo: Boolean) {
            val intent = Intent(context, CallService::class.java).putExtra(EXTRA_VIDEO, isVideo)
            try {
                context.startForegroundService(intent)
            } catch (_: Exception) {
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, CallService::class.java))
        }
    }
}
