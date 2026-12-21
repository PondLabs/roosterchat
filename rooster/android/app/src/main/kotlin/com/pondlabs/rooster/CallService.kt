package com.pondlabs.rooster

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/**
 * Runs for as long as we are in a call. Without it Android silences the
 * microphone soon after the app leaves the screen, and may end the app.
 *
 * Started by android_call_service.dart, always with the app on screen:
 * Android gives a service the microphone only then.
 */
class CallService : Service() {
    companion object {
        private const val CHANNEL_ID = "call"
        private const val NOTIFICATION_ID = 2001

        private var title = ""
        private var channelName = ""
        private var running = false

        fun start(context: Context, title: String, channelName: String) {
            this.title = title
            this.channelName = channelName
            running = true
            context.startService(Intent(context, CallService::class.java))
        }

        fun stop(context: Context) {
            running = false
            context.stopService(Intent(context, CallService::class.java))
        }

        /**
         * The app is on screen again, maybe from the question for the
         * microphone: a service that began without it can have it now.
         */
        fun refresh(context: Context) {
            if (!running) return
            try {
                context.startService(Intent(context, CallService::class.java))
            } catch (e: IllegalStateException) {
                // Some devices still count the app as off screen here.
                Log.w("CallService", "Could not start", e)
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL_ID, channelName, NotificationManager.IMPORTANCE_LOW))
        }

        val notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(title)
            .setSmallIcon(R.drawable.notification_icon)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setOngoing(true)
            .setContentIntent(PendingIntent.getActivity(
                this, 0, packageManager.getLaunchIntentForPackage(packageName),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
            .build()

        // Hearing the call needs no permission. The microphone type is
        // refused without the permission to record.
        var types = ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED) {
            types = types or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
        }
        try {
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, types)
        } catch (e: RuntimeException) {
            // The app left the screen before the service began. The call
            // goes on as it did without one, until the app is back.
            Log.w("CallService", "Could not run in the foreground", e)
        }
        return START_NOT_STICKY
    }

    /** Swiped away from the recent apps: no microphone stays open behind it. */
    override fun onTaskRemoved(rootIntent: Intent?) {
        running = false
        stopSelf()
    }
}
