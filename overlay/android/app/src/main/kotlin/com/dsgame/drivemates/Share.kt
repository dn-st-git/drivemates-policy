package com.dsgame.drivemates

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.location.Location
import android.os.Build
import android.util.Base64
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import java.security.SecureRandom
import java.util.concurrent.Executors
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** Encrypted location sharing. Everything leaving the phone is encrypted per friend. */
object Share {
    /** One thread, so uploads and deletions happen in order. */
    val worker = Executors.newSingleThreadExecutor()

    class Friend(val name: String, val publicKey: String, val key: ByteArray, val hidden: Boolean)

    fun enabled(c: Context) = Drive.prefs(c).getBoolean("sharing", false)

    /** Keeps the service running all the time, for instant alerts and live parked location. */
    fun alwaysLive(c: Context) = Drive.prefs(c).getBoolean("liveAlways", false)

    private fun driving(c: Context) = Drive.load(c).status == Status.DRIVING

    /**
     * The service, and with it the notification, is only needed while driving or navigating
     * (or if instant mode is chosen). Otherwise [BackgroundJob] checks in now and then.
     */
    fun wanted(c: Context) = navigating(c) ||
        (driving(c) && (enabled(c) || recordingNow(c))) ||
        (alwaysLive(c) && (enabled(c) || Alerts.enabled(c)))

    fun recordingNow(c: Context) = Trips.recording(c) && Drive.load(c).status == Status.DRIVING

    /** Expires by itself, so a forgotten journey cannot keep GPS busy forever. */
    fun navigating(c: Context) =
        System.currentTimeMillis() < Drive.prefs(c).getLong("navUntil", 0L)

    fun startNav(c: Context, name: String, lat: Double, lon: Double, eta: Long, seconds: Long, share: Boolean, etaFree: Long = 0L) {
        Drive.prefs(c).edit()
            .putString("destName", name.take(80))
            .putString("destLat", lat.toString()).putString("destLon", lon.toString())
            .putLong("eta", eta).putLong("etaFree", etaFree).putBoolean("shareDest", share)
            .putLong("navUntil", System.currentTimeMillis() + (seconds * 2 + 3600) * 1000)
            .apply()
        sync(c)
    }

    fun stopNav(c: Context) {
        Drive.prefs(c).edit()
            .remove("destName").remove("destLat").remove("destLon").remove("eta").remove("etaFree")
            .remove("shareDest").remove("navUntil").apply()
        sync(c)
    }

    /** The convoy I am in, if any. Expires by itself after six hours. */
    fun convoy(c: Context): JSONObject? {
        val value = JSONObject(Drive.prefs(c).getString("convoy", null) ?: return null)
        return if (System.currentTimeMillis() < value.getLong("until")) value else null
    }

    /** [others] are the public keys of the other people in the convoy. */
    fun joinConvoy(c: Context, id: String, name: String, lat: Double, lon: Double, others: List<String>) {
        val mine = SecureStore.get(c, "publicKey")
        val members = JSONArray(others.filter { it != mine }.distinct().take(11))
        Drive.prefs(c).edit().putString(
            "convoy",
            JSONObject().put("id", id.take(40)).put("name", name.take(80))
                .put("lat", lat).put("lon", lon).put("members", members)
                .put("until", System.currentTimeMillis() + 6 * 3600 * 1000L).toString()
        ).apply()
        sync(c)
    }

    fun leaveConvoy(c: Context) {
        Drive.prefs(c).edit().remove("convoy").apply()
        sync(c)
    }

    private fun granted(c: Context, p: String) =
        c.checkSelfPermission(p) == PackageManager.PERMISSION_GRANTED

    fun hasLocation(c: Context) = granted(c, Manifest.permission.ACCESS_FINE_LOCATION)

    fun hasBackground(c: Context) =
        Build.VERSION.SDK_INT < 29 || granted(c, Manifest.permission.ACCESS_BACKGROUND_LOCATION)

    /** Starts, updates or stops the sharing service to match the settings. */
    fun sync(c: Context) {
        val service = Intent(c, LocationService::class.java)
        if (!wanted(c) || !hasLocation(c) || (!hasBackground(c) && !navigating(c))) {
            c.stopService(service)
            BackgroundJob.schedule(c)
            return
        }
        BackgroundJob.cancel(c)
        try {
            c.startForegroundService(service)
        } catch (e: Exception) {
            Drive.log(c, "Could not start sharing: ${e.message}")
        }
    }

    fun friends(c: Context): List<Friend> {
        val list = JSONArray(SecureStore.get(c, "friends") ?: "[]")
        return (0 until list.length()).map {
            val f = list.getJSONObject(it)
            Friend(
                f.getString("name"), f.getString("publicKey"),
                Base64.decode(f.getString("pairKey"), Base64.DEFAULT), f.optBoolean("hidden")
            )
        }
    }

    /** An unguessable address, different in each direction. */
    fun box(key: ByteArray, senderPublicKey: String, purpose: String = "box"): String {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(key, "HmacSHA256"))
        return mac.doFinal("$purpose:$senderPublicKey".toByteArray())
            .joinToString("") { "%02x".format(it) }
    }

    fun seal(key: ByteArray, box: String, text: String): String {
        val iv = ByteArray(12).also { SecureRandom().nextBytes(it) }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))
        cipher.updateAAD(box.toByteArray())
        return Base64.encodeToString(iv + cipher.doFinal(text.toByteArray()), Base64.NO_WRAP)
    }

    fun open(key: ByteArray, box: String, sealed: String): String {
        val data = Base64.decode(sealed, Base64.DEFAULT)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, data, 0, 12))
        cipher.updateAAD(box.toByteArray())
        return String(cipher.doFinal(data, 12, data.size - 12))
    }

    fun call(function: String, body: JSONObject): String {
        check(Config.SERVER_URL.isNotEmpty() && Config.PUBLIC_KEY.isNotEmpty()) {
            "Server not set up in Config.kt"
        }
        val url = URL("${Config.SERVER_URL.trimEnd('/')}/rest/v1/rpc/$function")
        check(url.protocol == "https") { "Server address must start with https" }
        val connection = url.openConnection() as HttpURLConnection
        try {
            connection.connectTimeout = 10000
            connection.readTimeout = 10000
            connection.requestMethod = "POST"
            connection.doOutput = true
            connection.setRequestProperty("apikey", Config.PUBLIC_KEY)
            connection.setRequestProperty("Content-Type", "application/json")
            connection.outputStream.use { it.write(body.toString().toByteArray()) }
            val code = connection.responseCode
            check(code in 200..299) { "Server error $code" }
            return connection.inputStream.bufferedReader().use { it.readText() }
        } finally {
            connection.disconnect()
        }
    }

    /** Call on the worker thread. */
    fun upload(c: Context, l: Location) {
        if (!enabled(c)) return
        val mine = SecureStore.get(c, "publicKey") ?: return
        val driving = Drive.load(c).status == Status.DRIVING
        val boxes = ArrayList<String>()
        val datas = ArrayList<String>()
        for (f in friends(c).filter { !it.hidden }) {
            val update = JSONObject()
                .put("lat", l.latitude).put("lon", l.longitude).put("acc", l.accuracy.toDouble())
                .put("t", l.time).put("sent", System.currentTimeMillis())
                .put("driving", driving).put("trip", Trips.currentId(c))
                .put("battery", batteryLevel(c))
                .put("homeAt", Drive.prefs(c).getLong("homeAt", 0L))
            // Speed is only sent if you opt in.
            if (driving && l.hasSpeed() && Drive.prefs(c).getBoolean("shareSpeed", false)) {
                update.put("mph", Math.round(l.speed * 2.23694f))
            }
            Pokes.pending(c, f.publicKey)?.let { update.put("poke", it) }
            val p = Drive.prefs(c)
            if (navigating(c) && p.getBoolean("shareDest", false)) {
                val lat = p.getString("destLat", null)?.toDouble()
                val lon = p.getString("destLon", null)?.toDouble()
                if (lat != null && lon != null) {
                    update.put("dest", JSONObject().put("name", p.getString("destName", ""))
                        .put("lat", lat).put("lon", lon).put("eta", p.getLong("eta", 0L))
                        .put("etaFree", p.getLong("etaFree", 0L)))
                }
            }
            // Only people already in the convoy hear about it.
            convoy(c)?.let { cv ->
                val members = cv.getJSONArray("members")
                if ((0 until members.length()).any { members.getString(it) == f.publicKey }) {
                    update.put(
                        "convoy",
                        JSONObject().put("id", cv.getString("id")).put("name", cv.getString("name"))
                            .put("lat", cv.getDouble("lat")).put("lon", cv.getDouble("lon"))
                            .put("members", JSONArray(members.toString()).put(mine))
                    )
                }
            }
            val address = box(f.key, mine)
            boxes.add(address)
            datas.add(seal(f.key, address, update.toString()))
        }
        putAll(boxes, datas)
    }

    // Set when the server has no put_updates yet (an older server setup). Tried again later.
    @Volatile private var batchRetryAt = 0L

    /**
     * Sends every friend's update in one request, so friends are updated together and the phone
     * makes a single network trip. A server without put_updates gets one request per friend, as
     * before.
     */
    private fun putAll(boxes: List<String>, datas: List<String>) {
        if (boxes.isEmpty()) return
        if (System.currentTimeMillis() >= batchRetryAt) {
            try {
                for (start in boxes.indices step 50) {
                    val end = minOf(start + 50, boxes.size)
                    val stored = call(
                        "put_updates",
                        JSONObject().put("p_boxes", JSONArray(boxes.subList(start, end)))
                            .put("p_datas", JSONArray(datas.subList(start, end)))
                    ).trim().toIntOrNull()
                    check(stored == null || stored > 0) { "The server rejected the update" }
                }
                return
            } catch (e: IllegalStateException) {
                if (e.message != "Server error 404") throw e
                batchRetryAt = System.currentTimeMillis() + 10 * 60_000L
            }
        }
        for (i in boxes.indices) {
            call("put_update", JSONObject().put("p_box", boxes[i]).put("p_data", datas[i]))
        }
    }

    /** Removes my latest location for everyone. Call on the worker thread. */
    fun withdraw(c: Context, publicKey: String? = null) {
        val mine = SecureStore.get(c, "publicKey") ?: return
        for (f in friends(c).filter { publicKey == null || it.publicKey == publicKey }) {
            call("delete_update", JSONObject().put("p_box", box(f.key, mine)))
            // Hiding from or removing one friend takes back the profile too.
            if (publicKey != null) Profiles.withdraw(c, f, mine)
        }
    }

    /** Call on the worker thread. */
    fun fetch(c: Context): List<Map<String, Any>> {
        val byBox = friends(c).associateBy { box(it.key, it.publicKey) }
        if (byBox.isEmpty()) return emptyList()
        val rows = JSONArray(call("get_updates", JSONObject().put("p_boxes", JSONArray(byBox.keys.toList()))))
        return (0 until rows.length()).mapNotNull {
            try {
                val row = rows.getJSONObject(it)
                val address = row.getString("box")
                val f = byBox.getValue(address)
                val u = JSONObject(open(f.key, address, row.getString("data")))
                Alerts.check(c, f.name, f.publicKey, u)
                buildMap<String, Any> {
                    put("name", f.name)
                    put("publicKey", f.publicKey)
                    put("lat", u.getDouble("lat"))
                    put("lon", u.getDouble("lon"))
                    put("time", u.getLong("t"))
                    put("driving", u.getBoolean("driving"))
                    if (u.has("battery")) put("battery", u.getInt("battery"))
                    if (u.has("mph")) put("mph", u.getInt("mph"))
                    u.optJSONObject("convoy")?.let { cv ->
                        put("convoyId", cv.getString("id"))
                        put("convoyName", cv.getString("name"))
                        put("convoyLat", cv.getDouble("lat"))
                        put("convoyLon", cv.getDouble("lon"))
                        val members = cv.getJSONArray("members")
                        put("convoyMembers", (0 until members.length()).map { members.getString(it) })
                    }
                    u.optJSONObject("dest")?.let { d ->
                        put("destName", d.getString("name"))
                        put("destLat", d.getDouble("lat"))
                        put("destLon", d.getDouble("lon"))
                        put("eta", d.getLong("eta"))
                        if (d.optLong("etaFree", 0L) > 0L) put("etaFree", d.getLong("etaFree"))
                    }
                }
            } catch (e: Exception) {
                null // Anything that does not decrypt is ignored.
            }
        }
    }

    /** Round trip using a random address and key. */
    fun testServer() {
        val key = ByteArray(32).also { SecureRandom().nextBytes(it) }
        val address = box(key, "test")
        call("put_update", JSONObject().put("p_box", address).put("p_data", seal(key, address, "ok")))
        val rows = JSONArray(call("get_updates", JSONObject().put("p_boxes", JSONArray(listOf(address)))))
        check(open(key, address, rows.getJSONObject(0).getString("data")) == "ok")
        call("delete_update", JSONObject().put("p_box", address))
    }
}
