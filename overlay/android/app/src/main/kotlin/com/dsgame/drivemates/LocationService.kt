package com.dsgame.drivemates

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.location.Location
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import com.google.android.gms.location.LocationCallback
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationResult
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority

/** Runs while sharing is on, with a visible notification, even if the app is closed. */
class LocationService : Service() {
    companion object {
        const val CHANNEL = "sharing"

        fun createChannel(c: android.content.Context) {
            c.getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL, "Driving notification", NotificationManager.IMPORTANCE_LOW)
            )
        }
    }

    private val client by lazy { LocationServices.getFusedLocationProviderClient(this) }
    private var mode = -1
    private var lastPush = 0L

    private var last: Location? = null
    private var lastFixAt = 0L
    private var request: LocationRequest? = null
    private var wake: PowerManager.WakeLock? = null
    private var lastPoll = 0L
    private val handler = Handler(Looper.getMainLooper())

    private val callback = object : LocationCallback() {
        override fun onLocationResult(result: LocationResult) {
            val l = result.lastLocation ?: return
            last = l
            lastFixAt = System.currentTimeMillis()
            saveLocation(applicationContext, l)
            Trips.addPoint(applicationContext, l)
            Home.check(applicationContext, l)
            checkArrival(l)
            // Navigation reads GPS every second, but uploads stay about 10 seconds apart.
            if (System.currentTimeMillis() - lastPush >= 9_000L) push()
            poll() // Location updates also wake the phone, so check for alerts now.
        }
    }

    private val ticker = object : Runnable {
        override fun run() {
            watchdog()
            poll()
            handler.postDelayed(this, 30_000L)
        }
    }

    /**
     * While a drive is being recorded, makes sure fixes keep arriving. If none has come for a while
     * (the system can quietly throttle a background app), ask again and restart the updates.
     */
    private fun watchdog() {
        if (mode != 1 || !Trips.recording(this) || Trips.currentId(this) == 0L) return
        if (System.currentTimeMillis() - lastFixAt < 20_000L) return
        try {
            request?.let {
                client.removeLocationUpdates(callback)
                client.requestLocationUpdates(it, callback, Looper.getMainLooper())
            }
            client.getCurrentLocation(Priority.PRIORITY_HIGH_ACCURACY, null).addOnSuccessListener { l ->
                if (l != null) callback.onLocationResult(LocationResult.create(listOf(l)))
            }
        } catch (e: Exception) {
            Drive.log(this, "Location restart failed: ${e.message}")
        }
    }

    /** Keeps the processor awake while a drive is recorded so GPS points are not missed. */
    private fun holdAwake(on: Boolean) {
        try {
            if (on && wake == null) {
                wake = getSystemService(PowerManager::class.java)
                    .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "DriveMates:recording")
                    .apply { acquire(6 * 60 * 60 * 1000L) }
            } else if (!on) {
                wake?.let { if (it.isHeld) it.release() }
                wake = null
            }
        } catch (e: Exception) {
            Drive.log(this, "Wake lock: ${e.message}")
        }
    }

    private fun push() {
        val l = last ?: return
        val context = applicationContext
        if (!Share.enabled(context)) return
        lastPush = System.currentTimeMillis()
        Share.worker.execute {
            val status = try {
                Share.upload(context, l)
                "OK"
            } catch (e: Exception) {
                e.message ?: "Upload failed"
            }
            Drive.prefs(context).edit().putString("shareStatus", status).apply()
        }
    }

    private fun checkArrival(l: Location) {
        if (!Share.navigating(this)) return
        val p = Drive.prefs(this)
        val lat = p.getString("destLat", null)?.toDouble() ?: return
        val lon = p.getString("destLon", null)?.toDouble() ?: return
        val out = FloatArray(1)
        Location.distanceBetween(lat, lon, l.latitude, l.longitude, out)
        if (out[0] < 60) Share.stopNav(applicationContext)
    }

    private fun poll() {
        val context = applicationContext
        val now = System.currentTimeMillis()
        if (!Alerts.enabled(context) || now - lastPoll < 20_000L) return
        lastPoll = now
        Share.worker.execute {
            try {
                Share.fetch(context)
            } catch (e: Exception) {
                // Offline: try again on the next check.
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(10, notification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
            } else {
                startForeground(10, notification())
            }
            if (!Share.wanted(this)) {
                stopSelf()
                return START_NOT_STICKY
            }
            val now = when {
                Share.navigating(this) -> 2
                Drive.load(this).status == Status.DRIVING -> 1
                else -> 0
            }
            if (now != mode) {
                mode = now
                // Every second when navigating, every few seconds driving, otherwise every minute.
                val request = LocationRequest.Builder(
                    if (now > 0) Priority.PRIORITY_HIGH_ACCURACY else Priority.PRIORITY_BALANCED_POWER_ACCURACY,
                    // Recording a route needs closer points than sharing does.
                    when (now) { 2 -> 1_000L; 1 -> if (Trips.recording(this)) 2_000L else 10_000L; else -> 60_000L }
                ).build()
                this.request = request
                holdAwake(now == 1 && Trips.recording(this))
                client.removeLocationUpdates(callback)
                client.requestLocationUpdates(request, callback, Looper.getMainLooper())
            }
            push() // Send status changes and pokes straight away.
            handler.removeCallbacks(ticker)
            handler.post(ticker)
        } catch (e: Exception) {
            Drive.log(this, "Sharing stopped: ${e.message}")
            stopSelf()
            return START_NOT_STICKY
        }
        return START_STICKY
    }

    override fun onDestroy() {
        handler.removeCallbacks(ticker)
        client.removeLocationUpdates(callback)
        holdAwake(false)
        super.onDestroy()
    }

    private fun notification(): Notification {
        createChannel(this)
        val open = PendingIntent.getActivity(
            this, 3, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE
        )
        return Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_menu_mylocation)
            .setContentTitle(
                when {
                    Share.enabled(this) -> "Sharing your location with friends"
                    Share.recordingNow(this) -> "Recording your drive on this phone"
                    Share.navigating(this) -> "Navigating"
                    else -> "Instant friend alerts are on"
                }
            )
            .setContentText("Open DriveMates to change this.")
            .setContentIntent(open)
            .setOngoing(true)
            .build()
    }
}

fun saveLocation(c: android.content.Context, l: Location) {
    val edit = Drive.prefs(c).edit()
        .putString("myLat", l.latitude.toString())
        .putString("myLon", l.longitude.toString())
        .putFloat("myAccuracy", l.accuracy)
        .putLong("myTime", l.time)
        .putFloat("mySpeed", if (l.hasSpeed()) l.speed else -1f) // Metres per second.
    // Keep the last heading when stationary.
    if (l.hasBearing() && l.speed > 1.5f) edit.putFloat("myBearing", l.bearing)
    edit.apply()
}
