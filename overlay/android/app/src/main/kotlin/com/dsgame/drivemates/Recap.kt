package com.dsgame.drivemates

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent

/** A quiet notification when a drive has been saved. It stays on this phone. */
object Recap {
    private const val CHANNEL = "recaps"
    private const val ID = 7

    fun notifyLatest(c: Context) {
        val last = Trips.history(c).firstOrNull() ?: return
        val metric = SecureStore.get(c, "units") == "metric"
        val distance = if (metric) "%.1f km".format((last["metres"] as Double) / 1000.0)
        else "%.1f miles".format((last["metres"] as Double) / 1609.344)
        val minutes = (((last["end"] as Long) - (last["start"] as Long)) / 60000L).coerceAtLeast(1L)
        val time = if (minutes >= 60) "${minutes / 60} h ${minutes % 60} min" else "$minutes min"
        val manager = c.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, "Drive summaries", NotificationManager.IMPORTANCE_LOW)
        )
        val open = PendingIntent.getActivity(
            c, 7, Intent(c, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE
        )
        manager.notify(
            ID, Notification.Builder(c, CHANNEL)
                .setSmallIcon(android.R.drawable.ic_menu_directions)
                .setContentTitle("Drive saved")
                .setContentText("$distance in $time. Open Stats to see the route.")
                .setContentIntent(open)
                .setAutoCancel(true)
                .build()
        )
    }
}
