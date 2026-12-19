package com.dsgame.drivemates

import kotlin.math.asin
import kotlin.math.cos
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt

/** One GPS sample. mph is negative when the phone could not measure speed reliably. */
data class Sample(val t: Long, val lat: Double, val lon: Double, val mph: Double)

class Summary(
    val metres: Double, val movingMs: Long, val durationMs: Long, val topMph: Double,
    val bandsMs: LongArray, val overs: Int,
    val bandsKmMs: LongArray = LongArray(5), val oversKm: Int = 0
)

/** Turns raw GPS samples into a route and its figures. Pure Kotlin, no Android. */
object DriveStats {
    const val LIMIT = 70
    private const val MPH_PER_MS = 2.2369362920544
    private const val GAP_MS = 30_000L
    const val STATS_VERSION = 3

    /** 0: under 30, 1: 30-50, 2: 50-60, 3: 60-70, 4: over 70. Keep in step with speed.dart. */
    fun band(mph: Double): Int {
        val v = mph.roundToInt()
        return when {
            v > LIMIT -> 4
            v > 60 -> 3
            v > 50 -> 2
            v > 30 -> 1
            else -> 0
        }
    }

    /** The same five bands with round kilometre edges: 50, 80, 100 and 110 km/h. */
    fun bandKm(mph: Double): Int {
        val v = (mph * 1.609344).roundToInt()
        return when {
            v > 110 -> 4
            v > 100 -> 3
            v > 80 -> 2
            v > 50 -> 1
            else -> 0
        }
    }

    fun metresBetween(a: Sample, b: Sample): Double {
        val p = Math.PI / 180
        val h = sin((b.lat - a.lat) * p / 2).let { it * it } +
            cos(a.lat * p) * cos(b.lat * p) * sin((b.lon - a.lon) * p / 2).let { it * it }
        return 2 * 6_371_000.0 * asin(min(1.0, sqrt(h)))
    }

    /**
     * Removes standing-still jitter and impossible jumps, fills in missing speeds,
     * then takes the middle of three neighbouring speeds so one bad reading cannot show as speeding.
     */
    fun track(samples: List<Sample>): List<Sample> {
        val kept = ArrayList<Sample>()
        for (s in samples) {
            val last = kept.lastOrNull()
            if (last == null) {
                kept.add(s)
                continue
            }
            val dt = s.t - last.t
            if (dt <= 0) continue
            val d = metresBetween(last, s)
            if (d < 8 && s.mph < 3) continue
            val implied = d / (dt / 1000.0)
            if (implied > 70) continue // Faster than 156 mph: a GPS jump.
            val mph = when {
                s.mph >= 0 -> s.mph
                dt <= GAP_MS -> implied * MPH_PER_MS
                else -> 0.0
            }
            kept.add(s.copy(mph = mph))
        }
        return kept.mapIndexed { i, s ->
            val near = (i - 1..i + 1).mapNotNull { kept.getOrNull(it) }
                .filter { it.mph >= 0 && kotlin.math.abs(it.t - s.t) <= 15_000L }
                .map { it.mph }.sorted()
            val smooth = when (near.size) {
                3 -> near[1]
                2 -> near[0] // At the ends, take the lower of the two.
                else -> 0.0
            }
            s.copy(mph = smooth)
        }
    }

    fun summarise(track: List<Sample>): Summary {
        var metres = 0.0
        var moving = 0L
        var top = 0.0
        var overs = 0
        var over = false
        val bands = LongArray(5)
        val bandsKm = LongArray(5)
        var oversKm = 0
        var overKm = false
        for (i in 1 until track.size) {
            val a = track[i - 1]
            val b = track[i]
            val dt = b.t - a.t
            val d = metresBetween(a, b)
            metres += d
            if (dt <= GAP_MS) {
                if (b.mph >= 3) {
                    moving += dt
                    bands[band(b.mph)] += dt
                    bandsKm[bandKm(b.mph)] += dt
                }
            } else if (dt > 0) {
                // The phone was not recording for a while (for example the app was closed in the
                // background). Work out how fast we must have gone to cover the distance, so the
                // time counts and the average is not made up of distance with no time.
                val implied = d / (dt / 1000.0) * MPH_PER_MS
                if (implied in 3.0..156.0) {
                    moving += dt
                    bands[band(implied)] += dt
                    bandsKm[bandKm(implied)] += dt
                }
            }
            if (b.mph > top) top = b.mph
            val now = band(b.mph) == 4
            if (now && !over) overs++
            over = now
            val nowKm = bandKm(b.mph) == 4
            if (nowKm && !overKm) oversKm++
            overKm = nowKm
        }
        val duration = if (track.size > 1) track.last().t - track.first().t else 0L
        return Summary(metres, moving, duration, top, bands, overs, bandsKm, oversKm)
    }
}
