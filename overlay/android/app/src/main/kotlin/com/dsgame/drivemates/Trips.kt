package com.dsgame.drivemates

import android.content.Context
import android.location.Location
import android.os.Build
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/** Drive history and routes. Stored in this app's private files; never uploaded. */
object Trips {
    private const val MIN_METRES = 320.0 // About 0.2 miles.

    fun recording(c: Context) = Drive.prefs(c).getBoolean("recordDrives", true)

    private fun folder(c: Context) = File(c.filesDir, "drives").apply { mkdirs() }
    private fun indexFile(c: Context) = File(folder(c), "index.json")
    private fun routeFile(c: Context, start: Long) = File(folder(c), "$start.csv")

    private fun index(c: Context): JSONArray =
        indexFile(c).let { if (it.exists()) JSONArray(it.readText()) else JSONArray() }

    private fun saveIndex(c: Context, list: JSONArray) {
        // Write then rename, so a crash cannot leave half a file.
        val temp = File(folder(c), "index.tmp")
        temp.writeText(list.toString())
        temp.renameTo(indexFile(c))
    }

    private fun entries(list: JSONArray) = (0 until list.length()).map { list.getJSONObject(it) }

    private fun current(c: Context): JSONObject? =
        Drive.prefs(c).getString("trip", null)?.let { JSONObject(it) }

    /** Identifies the trip in progress, or 0. */
    fun currentId(c: Context): Long = current(c)?.getLong("start") ?: 0L

    /** Returns true when a finished drive was saved. */
    @Synchronized
    fun update(c: Context, status: Status): Boolean {
        val trip = current(c)
        val now = System.currentTimeMillis()
        if (status == Status.DRIVING && trip == null) {
            val last = entries(index(c)).firstOrNull()
            val start = if (last != null && now - last.getLong("end") < DriveLogic.RESUME_MS) {
                // A short stop continues the same drive, so friends are not alerted twice.
                // The earlier entry stays in the history while the drive runs, and is
                // replaced by the combined drive when it ends. Removing it here made the
                // week's miles, the under-70 streak and the last trip vanish until then.
                last.getLong("start")
            } else {
                now
            }
            Drive.prefs(c).edit().putString("trip", JSONObject().put("start", start).toString()).apply()
        } else if (status != Status.DRIVING && trip != null) {
            Drive.prefs(c).edit().remove("trip").apply()
            val start = trip.getLong("start")
            val raw = samples(c, start)
            val figures = DriveStats.summarise(DriveStats.track(raw))
            if (figures.metres < MIN_METRES) {
                // Say why, so a missing drive can be explained from Recent events.
                Drive.log(c, "Trip not saved: ${figures.metres.toInt()} m moved (needs ${MIN_METRES.toInt()}), " +
                    "${raw.size} GPS points" + if (raw.isEmpty()) " (no location recorded)" else "")
                // Keep the route if an earlier saved drive is using it.
                if (entries(index(c)).none { it.getLong("start") == start }) routeFile(c, start).delete()
                return false
            }
            Drive.log(c, "Trip saved: ${figures.metres.toInt()} m")
            val entry = JSONObject()
                .put("start", start).put("end", now)
                .put("metres", figures.metres).put("movingMs", figures.movingMs)
                .put("durationMs", figures.durationMs).put("topMph", figures.topMph)
                .put("bands", JSONArray(figures.bandsMs.toList())).put("overs", figures.overs)
                .put("bandsKm", JSONArray(figures.bandsKmMs.toList())).put("oversKm", figures.oversKm)
            // Replaces the earlier part of this drive if it was resumed after a short stop.
            saveIndex(c, JSONArray(listOf(entry) + entries(index(c)).filter { it.getLong("start") != start }))
            return true
        }
        return false
    }

    @Synchronized
    fun addPoint(c: Context, l: Location) {
        val start = currentId(c)
        // Poor fixes (in a train carriage, say) are kept down to 100 m so the route has fewer holes;
        // their speed is ignored below and the cleaning step discards any that jump.
        if (start == 0L || !recording(c) || l.accuracy > 100) return
        val unreliable = l.accuracy > 35 || (Build.VERSION.SDK_INT >= 26 && l.hasSpeedAccuracy() &&
            l.speedAccuracyMetersPerSecond > 3f)
        val mph = if (l.hasSpeed() && !unreliable) l.speed * 2.2369363 else -1.0
        routeFile(c, start).appendText("${l.time},${l.latitude},${l.longitude},$mph\n")
    }

    private fun samples(c: Context, start: Long): List<Sample> {
        val file = routeFile(c, start)
        if (!file.exists()) return emptyList()
        return file.readLines().mapNotNull { line ->
            val p = line.split(",")
            if (p.size != 4) return@mapNotNull null
            Sample(
                p[0].toLongOrNull() ?: return@mapNotNull null,
                p[1].toDoubleOrNull() ?: return@mapNotNull null,
                p[2].toDoubleOrNull() ?: return@mapNotNull null,
                p[3].toDoubleOrNull() ?: return@mapNotNull null
            )
        }
    }

    /** The cleaned route as [time, latitude, longitude, mph] rows. */
    @Synchronized
    fun route(c: Context, start: Long): List<List<Any>> =
        DriveStats.track(samples(c, start)).map { listOf<Any>(it.t, it.lat, it.lon, it.mph) }

    /**
     * One time: works out the figures again for drives saved before gaps in recording were
     * counted properly, which could make the average speed far too high.
     */
    private fun refigure(c: Context) {
        val prefs = Drive.prefs(c)
        if (prefs.getInt("statsVersion", 0) >= DriveStats.STATS_VERSION) return
        try {
            val list = index(c)
            val live = currentId(c)
            var changed = false
            for (i in 0 until list.length()) {
                val e = list.getJSONObject(i)
                val start = e.getLong("start")
                if (start == live || !e.has("bands") || !routeFile(c, start).exists()) continue
                val raw = samples(c, start)
                if (raw.size < 2) continue
                val f = DriveStats.summarise(DriveStats.track(raw))
                e.put("metres", f.metres).put("movingMs", f.movingMs)
                    .put("durationMs", f.durationMs).put("topMph", f.topMph)
                    .put("bands", JSONArray(f.bandsMs.toList())).put("overs", f.overs)
                    .put("bandsKm", JSONArray(f.bandsKmMs.toList())).put("oversKm", f.oversKm)
                changed = true
            }
            if (changed) saveIndex(c, list)
            prefs.edit().putInt("statsVersion", DriveStats.STATS_VERSION).apply()
        } catch (e: Exception) {
            Drive.log(c, "Could not refresh drive figures: ${e.message}")
        }
    }

    /** Newest first. Trips from the earlier version have a time and distance only. */
    @Synchronized
    fun history(c: Context): List<Map<String, Any>> {
        refigure(c)
        val old = JSONArray(Drive.prefs(c).getString("trips", "[]"))
        return (entries(index(c)) + entries(old)).map { t ->
            buildMap<String, Any> {
                put("start", t.getLong("start"))
                put("end", t.getLong("end"))
                put("metres", t.getDouble("metres"))
                if (t.has("bands")) {
                    put("movingMs", t.getLong("movingMs"))
                    put("durationMs", t.getLong("durationMs"))
                    put("topMph", t.getDouble("topMph"))
                    put("overs", t.getInt("overs"))
                    val bands = t.getJSONArray("bands")
                    put("bands", (0 until bands.length()).map { bands.getLong(it) })
                    if (t.has("bandsKm")) {
                        val km = t.getJSONArray("bandsKm")
                        put("bandsKm", (0 until km.length()).map { km.getLong(it) })
                        put("oversKm", t.getInt("oversKm"))
                    }
                }
            }
        }
    }

    /**
     * Every recorded drive as light-weight lines for the roads-driven map: [start, lines], where
     * each line is a flat list of latitude, longitude, latitude, longitude, and so on.
     *
     * Not synchronized on purpose: reading many files would hold up location recording. A
     * half-written last row is skipped when the file is read.
     */
    fun allRoutes(c: Context): List<Map<String, Any>> {
        val starts = entries(index(c)).map { it.getLong("start") }.toMutableList()
        val live = currentId(c)
        if (live != 0L && live !in starts) starts.add(live)
        return starts.mapNotNull { start ->
            val lines = simplify(DriveStats.track(samples(c, start)))
            if (lines.isEmpty()) null else mapOf("start" to start, "lines" to lines)
        }
    }

    /** Keeps a point about every 20 metres, and starts a new line after a gap or a jump. */
    private fun simplify(track: List<Sample>): List<DoubleArray> {
        val out = ArrayList<DoubleArray>()
        val line = ArrayList<Double>()
        fun finish() {
            if (line.size >= 4) out.add(line.toDoubleArray())
            line.clear()
        }
        var kept: Sample? = null
        var seen: Sample? = null
        for (s in track) {
            val before = seen
            if (before != null &&
                (s.t - before.t > 45_000 || DriveStats.metresBetween(before, s) > 400)
            ) {
                finish()
                kept = null
            }
            val last = kept
            if (last == null || DriveStats.metresBetween(last, s) >= 20) {
                line.add(s.lat)
                line.add(s.lon)
                kept = s
            }
            seen = s
        }
        // Make sure the line reaches the last point.
        val end = seen
        if (end != null && kept != null && kept !== end && line.size >= 2) {
            line.add(end.lat)
            line.add(end.lon)
        }
        finish()
        return out
    }

    @Synchronized
    fun delete(c: Context, start: Long) {
        saveIndex(c, JSONArray(entries(index(c)).filter { it.getLong("start") != start }))
        routeFile(c, start).delete()
        Photos.clearJournal(c, start)
        val old = JSONArray(Drive.prefs(c).getString("trips", "[]"))
        val keep = JSONArray(entries(old).filter { it.getLong("start") != start })
        Drive.prefs(c).edit().putString("trips", keep.toString()).apply()
    }

    /** Removes everything except a drive that is still in progress. */
    @Synchronized
    fun clear(c: Context) {
        val active = currentId(c)
        folder(c).listFiles()?.filter { it.name != "$active.csv" }?.forEach { it.delete() }
        Photos.clearAllJournals(c)
        Drive.prefs(c).edit().remove("trips").apply()
    }

    /**
     * Files that make up the drive history, for a backup: the index and the route of each saved
     * drive. A drive still in progress is left out.
     */
    @Synchronized
    fun backupFiles(c: Context): List<Pair<String, File>> {
        val out = ArrayList<Pair<String, File>>()
        if (indexFile(c).exists()) out.add("drives/index.json" to indexFile(c))
        for (e in entries(index(c))) {
            val file = routeFile(c, e.getLong("start"))
            if (file.exists()) out.add("drives/${file.name}" to file)
        }
        return out
    }

    /**
     * Adds the drives in [dir] (already checked by the backup code) to the ones on this phone.
     * A drive that is already here is kept as it is, so nothing newer is lost and nothing doubles up.
     */
    @Synchronized
    fun mergeFrom(c: Context, dir: File) {
        if (!dir.isDirectory) return
        val mine = entries(index(c))
        val have = mine.map { it.getLong("start") }.toMutableSet()
        val merged = JSONArray()
        mine.forEach { merged.put(it) }
        val theirs = File(dir, "index.json")
        if (theirs.exists()) {
            for (e in entries(JSONArray(theirs.readText()))) {
                if (have.add(e.getLong("start"))) merged.put(e)
            }
        }
        dir.listFiles()?.filter { it.name != "index.json" }?.forEach {
            val target = File(folder(c), it.name)
            if (!target.exists()) it.copyTo(target)
        }
        saveIndex(c, merged)
    }

    /** Replaces the drive history with the files in [dir] (already checked by the backup code). */
    @Synchronized
    fun restoreFrom(c: Context, dir: File) {
        if (!dir.isDirectory) return
        clear(c)
        dir.listFiles()?.forEach { it.copyTo(File(folder(c), it.name), overwrite = true) }
    }
}
