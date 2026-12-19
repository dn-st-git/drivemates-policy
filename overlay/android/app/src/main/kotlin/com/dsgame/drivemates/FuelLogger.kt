package com.dsgame.drivemates

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import org.json.JSONArray
import org.json.JSONObject

/**
 * Logs fuel use and driving style through the OBD2 adapter while a drive is happening.
 *
 * Fuel is worked out from the best thing the car reports: its own fuel rate, else the air flow
 * sensor, else an estimate from manifold pressure and engine size. It is an estimate, so the app
 * lets you correct it against the pump. Everything stays on this phone.
 */
object FuelLogger {
    private const val KEEP = 1000
    private const val MIN_METRES = 500.0

    @Volatile private var thread: Thread? = null
    @Volatile private var stopping = false

    fun start(c: Context) {
        val app = c.applicationContext
        val p = Drive.prefs(app)
        if (p.getString("obdAddress", null) == null) return
        synchronized(this) {
            if (thread?.isAlive == true) {
                stopping = false // A drive restarted before the last one finished closing.
                return
            }
            stopping = false
            thread = Thread {
                try {
                    run(app)
                } catch (e: Exception) {
                    Drive.log(app, "Fuel log stopped: ${e.message}")
                }
            }.also {
                it.isDaemon = true
                it.start()
            }
        }
    }

    fun stop() {
        stopping = true
    }

    /**
     * One pedal-like reading over a drive. Some cars send a throttle value that never changes
     * (or is always high), so a reading only counts if it moved around during the drive.
     */
    private class Sensor {
        var n = 0
        var min = Double.MAX_VALUE
        var max = -Double.MAX_VALUE
        var seconds = 0.0
        var highSeconds = 0.0
        fun add(v: Double, dt: Double, high: Boolean) {
            n++
            if (v < min) min = v
            if (v > max) max = v
            seconds += dt
            if (high) highSeconds += dt
        }
        fun usable(minRange: Double) =
            n >= 20 && max - min >= minRange && seconds > 0 && highSeconds / seconds < 0.5
    }

    private class Totals {
        var litres = 0.0
        var metres = 0.0
        var seconds = 0.0
        var throttleSeconds = 0.0 // Throttle percent times seconds.
        var flooredSeconds = 0.0
        val pedalThrottle = Sensor()
        val pedalLoad = Sensor()
        val pedalMap = Sensor()
        var mapPeak = 0
        var hardAccel = 0
        var hardBrake = 0
        val sources = mutableMapOf<String, Int>()
    }

    private class Health {
        var lastCheck = 0L
        var hotAlerted = false
        var lowFuelAlerted = false
        val volts = mutableListOf<Double>()
        val longTrim = mutableListOf<Double>() // Long-term fuel trim, percent.
        val shortTrim = mutableListOf<Double>()
        var oilHotAlerted = false
        val begun = System.currentTimeMillis()
        var peakCoolant = Int.MIN_VALUE
        var startCoolant = Int.MIN_VALUE // The first reading: a warm start means the engine was already hot.
        var reached80At = 0L // When the coolant first hit 80 degrees, 0 if it never did.
        var secondsHot = 0.0 // Time spent at 80 degrees or more.
    }

    private fun volts(link: Obd.Link): Double? =
        link.ask("ATRV", 1500).firstOrNull()?.removeSuffix("V")?.trim()?.toDoubleOrNull()

    /** Every ten seconds: warning light, engine heat, fuel level and battery voltage. */
    private fun health(c: Context, link: Obd.Link, h: Health) {
        val now = System.currentTimeMillis()
        if (now - h.lastCheck < 5_000) return
        h.lastCheck = now
        Obd.loggerSeen = now
        val live = JSONObject()
        try {
            volts(link)?.let { h.volts.add(it); live.put("adapterVolts", it) }
            Obd.payloads(link.ask("0105", 1500), "4105").firstOrNull()?.let { hex ->
                val temp = (Obd.byteAt(hex, 0) ?: return@let) - 40
                live.put("coolant", temp)
                if (h.startCoolant == Int.MIN_VALUE) h.startCoolant = temp
                if (temp > h.peakCoolant) h.peakCoolant = temp
                if (temp >= 80) {
                    if (h.reached80At == 0L) h.reached80At = now
                    h.secondsHot += 5.0
                }
                if (temp >= 112 && !h.hotAlerted) {
                    h.hotAlerted = true
                    CarAlerts.show(c, 31, "Engine running hot",
                        "Coolant is ${temp}°C. If it keeps rising, pull over somewhere safe and switch off.")
                }
            }
            // Fuel trim: how much the engine computer is adding or removing to keep the mixture right.
            Obd.payloads(link.ask("0107", 1500), "4107").firstOrNull()?.let { hex ->
                Obd.byteAt(hex, 0)?.let { h.longTrim.add(it * 100.0 / 128 - 100) }
            }
            Obd.payloads(link.ask("0106", 1500), "4106").firstOrNull()?.let { hex ->
                Obd.byteAt(hex, 0)?.let { h.shortTrim.add(it * 100.0 / 128 - 100) }
            }
            Obd.payloads(link.ask("015C", 1500), "415C").firstOrNull()?.let { hex ->
                val oil = (Obd.byteAt(hex, 0) ?: return@let) - 40
                live.put("oil", oil)
                if (oil >= 150 && !h.oilHotAlerted) {
                    h.oilHotAlerted = true
                    CarAlerts.show(c, 35, "Engine oil very hot",
                        "Oil is ${oil}°C. Ease off, and pull over somewhere safe if it keeps rising.")
                }
            }
            Obd.payloads(link.ask("0101", 1500), "4101").firstOrNull()?.let { hex ->
                val on = ((Obd.byteAt(hex, 0) ?: return@let) and 0x80) != 0
                val p = Drive.prefs(c)
                if (on != p.getBoolean("obdMil", false)) {
                    p.edit().putBoolean("obdMil", on).apply()
                    if (on) CarAlerts.show(c, 32, "Engine warning light came on",
                        "Open Read my car in DriveMates to see why.")
                }
            }
            Obd.payloads(link.ask("012F", 1500), "412F").firstOrNull()?.let { hex ->
                val pct = (Obd.byteAt(hex, 0) ?: return@let) * 100 / 255
                live.put("fuelLevel", pct)
                Drive.prefs(c).edit().putInt("obdFuelPct", pct).putLong("obdFuelAt", now).apply()
                if (pct <= 12 && !h.lowFuelAlerted) {
                    h.lowFuelAlerted = true
                    CarAlerts.show(c, 33, "Low on fuel", "About $pct% left. Open Fuel in DriveMates to find a station.")
                }
            }
            Obd.saveLive(c, live, now)
        } catch (e: java.io.IOException) {
            throw e
        } catch (e: Exception) {
            // A value the car does not report is simply skipped.
        }
    }

    /** At the end of a drive: the battery at rest against how it was charging while driving. */
    private fun saveBattery(c: Context, link: Obd.Link, h: Health) {
        try {
            val rest = volts(link)
            val run = if (h.volts.size >= 3) h.volts.average() else null
            if (rest == null && run == null) return
            val p = Drive.prefs(c)
            val old = try {
                JSONArray(p.getString("batteryLog", "[]"))
            } catch (e: Exception) {
                JSONArray()
            }
            val keep = JSONArray()
            for (i in maxOf(0, old.length() - 59) until old.length()) keep.put(old.get(i))
            val entry = JSONObject().put("t", System.currentTimeMillis())
            if (rest != null) entry.put("rest", rest)
            if (run != null) entry.put("run", run)
            keep.put(entry)
            p.edit().putString("batteryLog", keep.toString()).apply()
            val weekAgo = System.currentTimeMillis() - 7 * 24 * 3600_000L
            if (p.getLong("batteryAlertAt", 0L) < weekAgo) {
                val text = when {
                    run != null && run < 13.0 -> "The alternator is charging weakly (${"%.1f".format(run)} V while driving). Get it checked."
                    run != null && run > 15.0 -> "The battery is being overcharged (${"%.1f".format(run)} V while driving). Get it checked."
                    rest != null && rest < 12.2 -> "The battery is low at rest (${"%.1f".format(rest)} V). It may be getting weak."
                    else -> null
                }
                if (text != null) {
                    p.edit().putLong("batteryAlertAt", System.currentTimeMillis()).apply()
                    CarAlerts.show(c, 34, "Check your car battery", text)
                }
            }
        } catch (e: java.io.IOException) {
            // Link already gone.
        } catch (e: Exception) {
            // Optional, so ignore.
        }
    }

    /**
     * At the end of a drive: how hot the engine got and how long it took. The app uses this to say
     * whether your trips really warm the engine up. Only drives with a coolant reading count.
     */
    private fun saveWarmUp(c: Context, h: Health) {
        try {
            if (h.peakCoolant == Int.MIN_VALUE) return
            val p = Drive.prefs(c)
            val old = try {
                JSONArray(p.getString("warmLog", "[]"))
            } catch (e: Exception) {
                JSONArray()
            }
            val keep = JSONArray()
            for (i in maxOf(0, old.length() - 29) until old.length()) keep.put(old.get(i))
            val now = System.currentTimeMillis()
            val entry = JSONObject()
                .put("t", now)
                .put("driveMs", now - h.begun)
                .put("peak", h.peakCoolant)
                .put("start", h.startCoolant)
                .put("hotMs", (h.secondsHot * 1000).toLong())
            if (h.reached80At != 0L) entry.put("warmUpMs", h.reached80At - h.begun)
            keep.put(entry)
            p.edit().putString("warmLog", keep.toString()).apply()
        } catch (e: Exception) {
            // Optional, so ignore.
        }
    }

    /** At the end of a drive: the average fuel trims, so the app can notice a slow change. */
    private fun saveTrim(c: Context, h: Health) {
        try {
            if (h.longTrim.size < 3) return
            val p = Drive.prefs(c)
            val old = try {
                JSONArray(p.getString("trimLog", "[]"))
            } catch (e: Exception) {
                JSONArray()
            }
            val keep = JSONArray()
            for (i in maxOf(0, old.length() - 29) until old.length()) keep.put(old.get(i))
            val entry = JSONObject().put("t", System.currentTimeMillis()).put("long", h.longTrim.average())
            if (h.shortTrim.isNotEmpty()) entry.put("short", h.shortTrim.average())
            keep.put(entry)
            p.edit().putString("trimLog", keep.toString()).apply()
        } catch (e: Exception) {
            // Optional, so ignore.
        }
    }

    private fun run(c: Context) {
        if (!Obd.reading.compareAndSet(false, true)) return // A manual read is using the adapter.
        try {
            session(c)
        } finally {
            Obd.reading.set(false)
        }
    }

    private fun session(c: Context) {
        val p = Drive.prefs(c)
        val address = p.getString("obdAddress", null) ?: return
        val diesel = p.getString("fuelType", "petrol") == "diesel"
        if (p.getString("fuelType", "petrol") == "electric") return
        val engine = p.getFloat("engineLitres", 0f).toDouble()
        val price = p.getFloat("fuelPrice", 0f).toDouble()
        val logFuel = p.getBoolean("fuelLog", false)
        val started = System.currentTimeMillis()
        val t = Totals()
        val misses = mutableMapOf<String, Int>()
        var connectedOnce = false
        var prevSpeed = -1.0
        // Recent (time, speed) readings. Speed comes in whole km/h and at uneven moments, so a
        // single step looks like a hard start. Acceleration is judged over about two seconds.
        val recent = ArrayDeque<Pair<Long, Double>>()
        var lastTs = 0L
        var hardUp = false
        var hardDown = false
        val h = Health()

        fun value(link: Obd.Link, pid: String): String? {
            if ((misses[pid] ?: 0) >= 3) return null
            val hex = Obd.payloads(link.ask("01$pid", 1500), "41$pid").firstOrNull()
            if (hex == null) misses[pid] = (misses[pid] ?: 0) + 1 else misses[pid] = 0
            return hex
        }
        fun word(hex: String?): Int? {
            val a = hex?.let { Obd.byteAt(it, 0) } ?: return null
            val b = Obd.byteAt(hex, 1) ?: return null
            return a * 256 + b
        }
        fun byte(hex: String?): Int? = hex?.let { Obd.byteAt(it, 0) }

        while (!stopping) {
            val link = try {
                Obd.open(c, address)
            } catch (e: Exception) {
                // The car may not be on yet. Keep trying for a while, then give up.
                if (!connectedOnce && System.currentTimeMillis() - started > 10 * 60_000L) break
                if (connectedOnce && System.currentTimeMillis() - lastTs > 3 * 60_000L) break
                sleepWhile(15_000)
                continue
            }
            try {
                for (setup in listOf("ATZ", "ATE0", "ATL0", "ATS0", "ATH0", "ATSP0")) link.ask(setup, 4000)
                if (Obd.groups(link.ask("0100", 15000)).none { it.startsWith("41") }) {
                    sleepWhile(10_000)
                    continue
                }
                connectedOnce = true
                lastTs = 0L
                // The car's own total, which also counts drives made by other people.
                Obd.readOdometer(c, link)
                var failures = 0
                while (!stopping) {
                    if (!logFuel) {
                        health(c, link, h)
                        sleepWhile(2_000) // Only the mileage is wanted, so just keep the link open.
                        lastTs = System.currentTimeMillis()
                        continue
                    }
                    val speedHex = value(link, "0D")
                    val speed = byte(speedHex)
                    val readAt = System.currentTimeMillis()
                    if (speed == null) {
                        if (++failures >= 6) throw java.io.IOException("No answer from the car")
                        continue
                    }
                    failures = 0
                    health(c, link, h)
                    val now = System.currentTimeMillis()
                    val dt = if (lastTs == 0L) 0.0 else (now - lastTs) / 1000.0
                    lastTs = now
                    val ms = speed / 3.6
                    val throttle = byte(value(link, "11"))?.let { it * 100.0 / 255 }
                    // Engine load is a second opinion on the pedal, only asked for when the throttle
                    // reading is missing or looks stuck. Manifold pressure serves petrol engines.
                    val s1 = t.pedalThrottle
                    val throttleGood = throttle != null && (s1.n < 20 || s1.usable(15.0))
                    val load = if (throttleGood) null else byte(value(link, "04"))?.let { it * 100.0 / 255 }
                    val mapKpa = byte(value(link, "0B"))

                    // Work out fuel in litres per second from the best source available.
                    var perSecond: Double? = null
                    var source = ""
                    val rate = word(value(link, "5E"))
                    if (rate != null) {
                        perSecond = rate / 20.0 / 3600.0
                        source = "rate"
                    } else {
                        val density = if (diesel) 832.0 else 745.0
                        val stoich = if (diesel) 14.5 else 14.7
                        var air = word(value(link, "10"))?.let { it / 100.0 }
                        source = "maf"
                        if (air == null) {
                            val map = mapKpa
                            val intake = byte(value(link, "0F"))
                            val rpm = word(value(link, "0C"))?.let { it / 4.0 }
                            if (map != null && intake != null && rpm != null) {
                                val volume = (if (engine > 0) engine else 2.0) / 1000.0 * rpm / 120.0
                                air = map * 1000.0 * volume / (287.0 * (intake - 40 + 273.15)) * 1000.0 * 0.85
                                source = if (engine > 0) "map" else "map-guess"
                            }
                        }
                        if (air != null) {
                            val ratio = word(value(link, "24")) ?: word(value(link, "34"))
                            var lambda = ratio?.let { it / 32768.0 }
                            if (lambda != null && lambda < 0.4) lambda = null
                            if (lambda == null && diesel) {
                                // Diesels run lean and no sensor says by how much, so go by engine load.
                                val load = byte(value(link, "04"))?.let { it * 100.0 / 255 } ?: 40.0
                                lambda = 1.3 + 2.7 * (1.0 - load / 100.0)
                                source = "$source-rough"
                            }
                            perSecond = air / (stoich * (lambda ?: 1.0)) / density
                        }
                    }

                    if (dt in 0.05..5.0) {
                        t.seconds += dt
                        t.metres += ms * dt
                        if (perSecond != null) {
                            t.litres += perSecond * dt
                            t.sources[source] = (t.sources[source] ?: 0) + 1
                        }
                        if (throttle != null) {
                            t.throttleSeconds += throttle * dt
                            t.pedalThrottle.add(throttle, dt, throttle >= 80)
                        }
                        if (load != null) t.pedalLoad.add(load, dt, load >= 85)
                        if (mapKpa != null) {
                            if (mapKpa > t.mapPeak) t.mapPeak = mapKpa
                            // Near outside air pressure means the throttle is wide open, on engines
                            // without a turbo. Turbo engines are filtered out when the drive ends.
                            if (!diesel) t.pedalMap.add(mapKpa.toDouble(), dt, mapKpa >= 92)
                        }
                        recent.addLast(Pair(readAt, ms))
                        while (recent.size > 2 && readAt - recent.first().first > 2500L) recent.removeFirst()
                        val first = recent.first()
                        val span = (readAt - first.first) / 1000.0
                        if (span >= 1.2) {
                            val accel = (ms - first.second) / span
                            // Sharp: a normal pull-away is about 1.5 to 2.5 m/s2, flat out is 3.5 or more.
                            // A car can pull less hard the faster it goes, so the line eases with speed.
                            val limit = maxOf(2.0, 3.5 - 1.5 * (ms / 30.0))
                            if (accel > limit && !hardUp) {
                                t.hardAccel++
                                hardUp = true
                            } else if (accel < 1.5) {
                                hardUp = false
                            }
                            if (accel < -4.0 && !hardDown) {
                                t.hardBrake++
                                hardDown = true
                            } else if (accel > -1.5) {
                                hardDown = false
                            }
                        }
                    }
                    prevSpeed = ms
                }
                // The drive is over, so read the odometer again while still connected.
                Obd.readOdometer(c, link)
                saveBattery(c, link, h)
                saveWarmUp(c, h)
                saveTrim(c, h)
            } catch (e: Exception) {
                lastTs = System.currentTimeMillis() // Keeps the clock for giving up.
                prevSpeed = -1.0
                recent.clear()
                sleepWhile(8_000)
            } finally {
                link.close()
            }
        }
        if (logFuel) finish(c, started, t, price)
    }

    private fun sleepWhile(ms: Long) {
        var left = ms
        while (left > 0 && !stopping) {
            Thread.sleep(minOf(left, 500))
            left -= 500
        }
    }

    private fun finish(c: Context, started: Long, t: Totals, price: Double) {
        if (t.metres < MIN_METRES || t.seconds < 30) {
            Drive.log(c, "Fuel log: drive too short to keep (${t.metres.toInt()} m)")
            return
        }
        val source = t.sources.maxByOrNull { it.value }?.key ?: "none"
        if (source == "none") {
            Drive.log(c, "Fuel log: the car gave no fuel data")
        }
        // Pick the pedal reading to trust: throttle, else engine load, else manifold pressure
        // (never on turbo or diesel engines, where it sits at or above outside air pressure).
        val p = Drive.prefs(c)
        if (t.mapPeak > 105) p.edit().putBoolean("turboSeen", true).apply()
        val turbo = t.mapPeak > 105 || p.getBoolean("turboSeen", false) ||
            p.getString("fuelType", "petrol") == "diesel"
        var pedal = "none"
        var floored = 0.0
        if (t.pedalThrottle.usable(15.0)) {
            pedal = "throttle"; floored = t.pedalThrottle.highSeconds
        } else if (t.pedalLoad.usable(25.0)) {
            pedal = "load"; floored = t.pedalLoad.highSeconds
        } else if (!turbo && t.pedalMap.usable(25.0)) {
            pedal = "map"; floored = t.pedalMap.highSeconds
        }
        Drive.log(c, "Fuel log: pedal reading = $pedal")
        val record = JSONObject()
            .put("pedal", pedal)
            .put("t0", started)
            .put("t1", System.currentTimeMillis())
            .put("litres", if (source == "none") 0.0 else t.litres)
            .put("metres", t.metres)
            .put("secs", t.seconds)
            .put("thr", if (pedal == "throttle") t.throttleSeconds / t.seconds else 0.0)
            .put("floored", floored)
            .put("hardAccel", t.hardAccel)
            .put("hardBrake", t.hardBrake)
            .put("price", price)
            .put("src", source)
        synchronized(this) {
            val p = Drive.prefs(c)
            val old = try {
                JSONArray(p.getString("fuelTrips", "[]"))
            } catch (e: Exception) {
                JSONArray()
            }
            val keep = JSONArray()
            for (i in maxOf(0, old.length() - KEEP + 1) until old.length()) keep.put(old.get(i))
            keep.put(record)
            p.edit().putString("fuelTrips", keep.toString()).apply()
        }
        if (Drive.prefs(c).getBoolean("shareEco", false)) {
            val app = c.applicationContext
            Share.worker.execute {
                try {
                    Profiles.sync(app)
                } catch (e: Exception) {
                    // Sent next time.
                }
            }
        }
        Drive.log(c, "Fuel log saved: ${"%.2f".format(t.litres)} L over ${(t.metres / 1000).toInt()} km ($source)")
    }

    fun trips(c: Context): String = Drive.prefs(c).getString("fuelTrips", "[]") ?: "[]"

    fun delete(c: Context, t0: Long) {
        synchronized(this) {
            val p = Drive.prefs(c)
            val old = try {
                JSONArray(p.getString("fuelTrips", "[]"))
            } catch (e: Exception) {
                return
            }
            val keep = JSONArray()
            for (i in 0 until old.length()) if (old.getJSONObject(i).optLong("t0") != t0) keep.put(old.get(i))
            p.edit().putString("fuelTrips", keep.toString()).apply()
        }
    }

    /** Average driving style over the last 30 days, 0 to 100 (high is smooth). Needs 3 drives. */
    fun ecoScore(c: Context): Int? {
        val trips = try {
            JSONArray(Drive.prefs(c).getString("fuelTrips", "[]"))
        } catch (e: Exception) {
            return null
        }
        val from = System.currentTimeMillis() - 30 * 24 * 3600_000L
        val scores = mutableListOf<Double>()
        for (i in 0 until trips.length()) {
            val t = trips.getJSONObject(i)
            val metres = t.optDouble("metres")
            val secs = t.optDouble("secs")
            if (t.optLong("t0") < from || metres < 1000 || secs <= 0) continue
            val flat = t.optDouble("floored") / secs * 100
            val per10km = (t.optInt("hardAccel") + t.optInt("hardBrake")) / (metres / 10000)
            scores.add((100 - flat * 1.5 - per10km * 4).coerceIn(0.0, 100.0))
        }
        return if (scores.size >= 3) Math.round(scores.average()).toInt() else null
    }

    fun configure(c: Context, enabled: Boolean, price: Double, fuel: String, engine: Double, shareEco: Boolean) {
        val p = Drive.prefs(c)
        val eco = p.getBoolean("shareEco", false)
        p.edit()
            .putBoolean("fuelLog", enabled)
            .putFloat("fuelPrice", price.toFloat())
            .putString("fuelType", fuel)
            .putFloat("engineLitres", engine.toFloat())
            .putBoolean("shareEco", shareEco)
            .apply()
        if (!enabled) stop()
        if (eco != shareEco) {
            val app = c.applicationContext
            Share.worker.execute {
                try {
                    Profiles.sync(app)
                } catch (e: Exception) {
                    // Sent next time.
                }
            }
        }
    }
}

/** Notifications about the car itself. */
object CarAlerts {
    fun show(c: Context, id: Int, title: String, text: String) {
        val manager = c.getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel("car", "Car alerts", NotificationManager.IMPORTANCE_HIGH))
        val open = PendingIntent.getActivity(c, 7, Intent(c, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        manager.notify(
            id, Notification.Builder(c, "car")
                .setSmallIcon(android.R.drawable.ic_dialog_alert)
                .setContentTitle(title)
                .setContentText(text)
                .setStyle(Notification.BigTextStyle().bigText(text))
                .setContentIntent(open)
                .setAutoCancel(true)
                .build()
        )
    }
}
