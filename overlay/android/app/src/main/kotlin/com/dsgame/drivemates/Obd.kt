package com.dsgame.drivemates

import android.annotation.SuppressLint
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothSocket
import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.Closeable
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * Talks to a Bluetooth OBD2 adapter (the common ELM327 kind) to read the car's odometer where it
 * reports one, the warning light, fault codes and a few live values. It only reads. It never
 * clears codes or changes anything in the car, and everything stays on this phone.
 *
 * Most adapters allow one app at a time, so close any other OBD app first.
 */
object Obd {
    private val SPP: UUID = UUID.fromString("00001101-0000-1000-8000-00805F9B34FB")
    private const val HISTORY = 200

    /** Reading can take a while, so it has its own thread and never holds up syncing. */
    val worker = Executors.newSingleThreadExecutor()
    val reading = AtomicBoolean(false)

    /** When the background logger last read the car. While it is running it owns the adapter. */
    @Volatile var loggerSeen = 0L

    fun saveLive(c: Context, live: JSONObject, at: Long) {
        Drive.prefs(c).edit().putString("obdLive", live.put("at", at).toString()).apply()
    }

    /**
     * The last full reading with the newest live values laid over it, if the background logger has
     * seen the car in the last minute. Without this the values would stay as they were at the
     * moment of the full read.
     */
    fun merged(c: Context): JSONObject? {
        val p = Drive.prefs(c)
        val base = try {
            JSONObject(p.getString("obdLast", null) ?: return null)
        } catch (e: Exception) {
            return null
        }
        val live = try {
            JSONObject(p.getString("obdLive", null) ?: return base)
        } catch (e: Exception) {
            return base
        }
        val at = live.optLong("at")
        if (System.currentTimeMillis() - at > 20_000L) return base
        for (key in listOf("coolant", "oil", "fuelLevel", "adapterVolts")) {
            if (live.has(key)) base.put(key, live.get(key))
        }
        base.put("at", at).put("live", true)
        return base
    }

    /** A live connection to the adapter, however it is attached. */
    abstract class Link : Closeable {
        protected abstract fun available(): Int
        protected abstract fun read(): Int
        protected abstract fun write(bytes: ByteArray)

        /** Sends one command and returns the reply lines, up to the '>' prompt. */
        fun ask(command: String, timeoutMs: Long = 5000): List<String> {
            while (available() > 0) read() // Throw away anything left over.
            write((command + "\r").toByteArray())
            val text = StringBuilder()
            val end = System.currentTimeMillis() + timeoutMs
            while (System.currentTimeMillis() < end) {
                if (available() > 0) {
                    val ch = read()
                    if (ch < 0 || ch.toChar() == '>') break
                    text.append(ch.toChar())
                } else {
                    Thread.sleep(15)
                }
            }
            return text.toString().split('\r', '\n').map { it.trim() }
                .filter { it.isNotEmpty() && !it.equals(command, ignoreCase = true) }
        }
    }

    private class ClassicLink(private val socket: BluetoothSocket) : Link() {
        private val input = socket.inputStream
        private val output = socket.outputStream
        override fun available(): Int = input.available()
        override fun read(): Int = input.read()
        override fun write(bytes: ByteArray) {
            output.write(bytes)
            output.flush()
        }

        override fun close() {
            try {
                socket.close()
            } catch (e: Exception) {
                // Already closed.
            }
        }
    }

    @SuppressLint("MissingPermission")
    fun open(c: Context, address: String): Link {
        val adapter = c.getSystemService(BluetoothManager::class.java).adapter
            ?: error("This phone has no Bluetooth.")
        check(adapter.isEnabled) { "Turn Bluetooth on first." }
        val device = adapter.getRemoteDevice(address)
        adapter.cancelDiscovery()
        val failure = "Could not connect. Close any other OBD app, check the adapter is plugged in " +
            "and the ignition is on. If it is a Bluetooth Classic adapter, pair it in Android's " +
            "Bluetooth settings first."
        if (Drive.prefs(c).getString("obdMode", "classic") == "ble") {
            try {
                return ObdBle.open(c, device)
            } catch (e: IOException) {
                error(failure)
            }
        }
        try {
            return openClassic(device)
        } catch (e: Exception) {
            // A phone-paired adapter can support both kinds, so give Low Energy a go.
            if (device.type != BluetoothDevice.DEVICE_TYPE_CLASSIC) {
                try {
                    return ObdBle.open(c, device)
                } catch (second: IOException) {
                    // Fall through to the message.
                }
            }
            error(failure)
        }
    }

    @SuppressLint("MissingPermission")
    private fun connectWithin(socket: BluetoothSocket) {
        // connect() can wait for ever if something else has the adapter, so cut it off.
        val guard = Thread {
            try {
                Thread.sleep(25_000L)
                socket.close()
            } catch (e: InterruptedException) {
                // Connected in time.
            } catch (e: Exception) {
                // Already closed.
            }
        }
        guard.isDaemon = true
        guard.start()
        try {
            socket.connect()
        } finally {
            guard.interrupt()
        }
    }

    @SuppressLint("MissingPermission")
    private fun openClassic(device: BluetoothDevice): Link {
        var socket = device.createRfcommSocketToServiceRecord(SPP)
        try {
            connectWithin(socket)
        } catch (first: Exception) {
            try {
                socket.close()
            } catch (e: Exception) {
                // Nothing to close.
            }
            // A few adapters only answer on channel 1.
            socket = device.javaClass.getMethod("createRfcommSocket", Int::class.javaPrimitiveType)
                .invoke(device, 1) as BluetoothSocket
            connectWithin(socket)
        }
        return ClassicLink(socket)
    }

    // ---- Reading replies ----

    /**
     * Turns reply lines into hex strings, one per ECU reply. Adapters answer in a few shapes:
     * a plain line, or a three digit length line followed by numbered lines for longer replies.
     * Anything with letters outside hex, such as NO DATA or SEARCHING..., is skipped.
     */
    fun groups(lines: List<String>): List<String> {
        val out = mutableListOf<StringBuilder>()
        for (raw in lines) {
            val line = raw.replace(" ", "").uppercase()
            if (line.isEmpty() || line.any { !(it in '0'..'9' || it in 'A'..'F' || it == ':') }) continue
            val colon = line.indexOf(':')
            when {
                colon > 0 -> if (out.isNotEmpty()) out.last().append(line.substring(colon + 1))
                line.length == 3 -> out.add(StringBuilder())
                else -> out.add(StringBuilder(line))
            }
        }
        return out.map { it.toString() }.filter { it.isNotEmpty() }
    }

    /** The data after [header] (for example "4105") in every reply that starts with it. */
    fun payloads(lines: List<String>, header: String): List<String> =
        groups(lines).filter { it.startsWith(header) }.map { it.substring(header.length) }

    fun byteAt(hex: String, index: Int): Int? =
        if (hex.length >= index * 2 + 2) hex.substring(index * 2, index * 2 + 2).toInt(16) else null

    private fun decode(pair: String): String {
        val v = pair.toInt(16)
        val letter = "PCBU"[(v shr 14) and 3]
        val digit = (v shr 12) and 3
        return "$letter$digit" + "%03X".format(v and 0xFFF)
    }

    private fun codes(link: Link, mode: String, isCan: Boolean): List<String> {
        val header = "%02X".format(mode.toInt(16) + 0x40)
        val found = mutableListOf<String>()
        for (hex in payloads(link.ask(mode, 8000), header)) {
            // On CAN cars the reply starts with how many codes follow; older buses do not say.
            val body = if (isCan) hex.drop(2) else hex
            var i = 0
            while (i + 4 <= body.length) {
                val pair = body.substring(i, i + 4)
                i += 4
                if (pair != "0000") found.add(decode(pair))
            }
        }
        return found.distinct()
    }

    private fun <T> tryRead(block: () -> T?): T? = try {
        block()
    } catch (e: Exception) {
        null
    }

    private fun single(link: Link, pid: String): String? =
        payloads(link.ask("01$pid"), "41$pid").firstOrNull()

    // ---- The reading ----

    fun read(c: Context): JSONObject {
        val address = Drive.prefs(c).getString("obdAddress", null)
            ?: error("Choose your OBD adapter first.")
        // The background logger already has the adapter while a drive is being logged, and the
        // adapter only talks to one app at a time. So hand back what it is seeing right now.
        // Only when it really has fresh values. Otherwise do a proper read, so the screen never
        // shows an old reading with the battery, coolant and the rest missing.
        if (System.currentTimeMillis() - loggerSeen < 30_000L) {
            merged(c)?.takeIf { it.optBoolean("live") }?.let { return it }
        }
        check(reading.compareAndSet(false, true)) { "Already reading. Give it a moment." }
        try {
            val out = JSONObject().put("at", System.currentTimeMillis())
            try {
                open(c, address).use { link -> readAll(link, out) }
            } catch (e: SecurityException) {
                error("Allow 'Nearby devices' for DriveMates in Android's app settings.")
            }
            remember(c, out)
            return out
        } finally {
            reading.set(false)
        }
    }

    private fun readAll(link: Link, out: JSONObject) {
        val hello = link.ask("ATZ", 4000)
        out.put("adapter", hello.lastOrNull() ?: "")
        for (setup in listOf("ATE0", "ATL0", "ATS0", "ATH0", "ATSP0")) link.ask(setup)
        // The first real request makes the adapter find out how the car talks. It can be slow.
        val first = link.ask("0100", 15000)
        check(groups(first).any { it.startsWith("41") }) {
            "The adapter answered, but the car did not. Turn the ignition on and try again."
        }
        val protocol = link.ask("ATDPN").firstOrNull()?.removePrefix("A") ?: ""
        val isCan = protocol.firstOrNull()?.let { it in '6'..'9' } ?: false
        out.put("protocol", protocol)

        // Odometer: only newer cars answer this standard request (PID A6, tenths of a kilometre).
        tryRead { single(link, "A6") }?.takeIf { it.length >= 8 }?.let {
            val km = it.substring(0, 8).toLong(16) / 10.0
            if (km > 0) out.put("odometerKm", km)
        }
        tryRead { single(link, "31") }?.let { hex ->
            val a = byteAt(hex, 0)
            val b = byteAt(hex, 1)
            if (a != null && b != null) out.put("sinceClearedKm", a * 256 + b)
        }
        tryRead { single(link, "01") }?.let { hex ->
            byteAt(hex, 0)?.let {
                out.put("mil", (it and 0x80) != 0).put("milCount", it and 0x7F)
            }
            // Readiness tests: has the car finished checking its own emissions systems? Many
            // emissions (MOT) tests want these complete, and they reset after a battery
            // disconnect or after codes are cleared.
            val bB = byteAt(hex, 1)
            val bC = byteAt(hex, 2)
            val bD = byteAt(hex, 3)
            if (bB != null && bC != null && bD != null) {
                val diesel = (bB and 0x08) != 0
                val waiting = JSONArray()
                val continuous = listOf("Misfire monitor", "Fuel system monitor", "Component monitor")
                for (i in 0..2) if ((bB and (1 shl i)) != 0 && (bB and (1 shl (i + 4))) != 0) waiting.put(continuous[i])
                val spark = listOf("Catalyst", "Heated catalyst", "Fuel vapour system", "Secondary air", "Air conditioning",
                    "Oxygen sensor", "Oxygen sensor heater", "Exhaust gas recirculation")
                val compression = listOf("Catalyst", "NOx after-treatment", "", "Boost pressure", "",
                    "Exhaust sensor", "Particulate filter", "Exhaust gas recirculation")
                val names = if (diesel) compression else spark
                for (i in 0..7) {
                    val name = names[i]
                    if (name.isEmpty() || (!diesel && i == 4)) continue // Air con is not part of an emissions check.
                    if ((bC and (1 shl i)) != 0 && (bD and (1 shl i)) != 0) waiting.put(name)
                }
                out.put("notReady", waiting)
            }
        }
        out.put("stored", JSONArray(tryRead { codes(link, "03", isCan) } ?: emptyList<String>()))
        out.put("pending", JSONArray(tryRead { codes(link, "07", isCan) } ?: emptyList<String>()))
        out.put("permanent", JSONArray(tryRead { codes(link, "0A", isCan) } ?: emptyList<String>()))

        // Live values. Each is skipped quietly if this car does not report it.
        tryRead { single(link, "05") }?.let { hex -> byteAt(hex, 0)?.let { out.put("coolant", it - 40) } }
        tryRead { single(link, "5C") }?.let { hex -> byteAt(hex, 0)?.let { out.put("oil", it - 40) } }
        tryRead { single(link, "2F") }?.let { hex -> byteAt(hex, 0)?.let { out.put("fuelLevel", it * 100 / 255) } }
        tryRead { single(link, "46") }?.let { hex -> byteAt(hex, 0)?.let { out.put("outside", it - 40) } }
        tryRead { single(link, "42") }?.let { hex ->
            val a = byteAt(hex, 0)
            val b = byteAt(hex, 1)
            if (a != null && b != null) out.put("carVolts", (a * 256 + b) / 1000.0)
        }
        // The adapter measures the battery itself, which works even when the car does not say.
        tryRead { link.ask("ATRV").firstOrNull()?.removeSuffix("V")?.trim()?.toDoubleOrNull() }
            ?.let { out.put("adapterVolts", it) }
    }

    /** Keeps the latest reading, a history of mileage, and when each code was first seen. */
    private fun remember(c: Context, out: JSONObject) {
        val p = Drive.prefs(c)
        val edit = p.edit().putString("obdLast", out.toString())
        out.optDouble("odometerKm", Double.NaN).takeIf { !it.isNaN() }?.let { km ->
            val history = try {
                JSONArray(p.getString("obdHistory", "[]"))
            } catch (e: Exception) {
                JSONArray()
            }
            val keep = JSONArray()
            val from = maxOf(0, history.length() - HISTORY + 1)
            for (i in from until history.length()) keep.put(history.get(i))
            keep.put(JSONObject().put("t", out.getLong("at")).put("km", km))
            edit.putString("obdHistory", keep.toString())
            edit.putString("obdOdoKm", km.toString()).putLong("obdOdoAt", out.getLong("at"))
        }
        val seen = try {
            JSONObject(p.getString("obdSeen", "{}"))
        } catch (e: Exception) {
            JSONObject()
        }
        val now = out.getLong("at")
        for (key in listOf("stored", "pending", "permanent")) {
            val list = out.optJSONArray(key) ?: continue
            for (i in 0 until list.length()) {
                val code = list.getString(i)
                if (!seen.has(code)) seen.put(code, now)
            }
        }
        edit.putString("obdSeen", seen.toString()).apply()
        // Tell the app when each code was first seen, so it can show how long it has been there.
        val times = JSONObject()
        for (key in listOf("stored", "pending", "permanent")) {
            val list = out.optJSONArray(key) ?: continue
            for (i in 0 until list.length()) times.put(list.getString(i), seen.optLong(list.getString(i)))
        }
        out.put("firstSeen", times)
    }

    fun info(c: Context): Map<String, Any?> {
        val p = Drive.prefs(c)
        return mapOf(
            "name" to p.getString("obdName", null),
            "mode" to p.getString("obdMode", "classic"),
            "address" to p.getString("obdAddress", null),
            "last" to (merged(c) ?: p.getString("obdLast", null)?.let { JSONObject(it) })?.toString(),
            "odoKm" to p.getString("obdOdoKm", null)?.toDoubleOrNull(),
            "odoAt" to p.getLong("obdOdoAt", 0L),
            "battery" to p.getString("batteryLog", null),
            "warm" to p.getString("warmLog", null),
            "trim" to p.getString("trimLog", null),
            "fuelPct" to (if (p.contains("obdFuelPct")) p.getInt("obdFuelPct", 0) else null),
            "fuelAt" to p.getLong("obdFuelAt", 0L),
            "mil" to p.getBoolean("obdMil", false)
        )
    }

    /** Forgets the adapter, so DriveMates stops using it and another app can have it. */
    fun forget(c: Context) {
        Drive.prefs(c).edit().remove("obdName").remove("obdAddress").remove("obdMode")
            .remove("obdLast").remove("obdLive").apply()
        loggerSeen = 0L
    }

    fun choose(c: Context, name: String?, address: String?, mode: String? = null) {
        Drive.prefs(c).edit().putString("obdName", name).putString("obdAddress", address)
            .putString("obdMode", if (mode == "ble") "ble" else "classic").apply()
    }

    /** Reads just the odometer, for use while a link is already open. */
    fun readOdometer(c: Context, link: Link) {
        try {
            val hex = payloads(link.ask("01A6", 2500), "41A6").firstOrNull() ?: return
            if (hex.length < 8) return
            val km = hex.substring(0, 8).toLong(16) / 10.0
            if (km <= 0) return
            val p = Drive.prefs(c)
            val now = System.currentTimeMillis()
            val history = try {
                JSONArray(p.getString("obdHistory", "[]"))
            } catch (e: Exception) {
                JSONArray()
            }
            val keep = JSONArray()
            for (i in maxOf(0, history.length() - HISTORY + 1) until history.length()) keep.put(history.get(i))
            keep.put(JSONObject().put("t", now).put("km", km))
            p.edit().putString("obdHistory", keep.toString())
                .putString("obdOdoKm", km.toString()).putLong("obdOdoAt", now).apply()
        } catch (e: Exception) {
            // Many cars do not report it. Nothing to do.
        }
    }
}
