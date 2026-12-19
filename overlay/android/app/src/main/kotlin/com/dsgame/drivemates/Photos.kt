package com.dsgame.drivemates

import kotlin.io.OnErrorAction
import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import android.media.ExifInterface
import java.io.ByteArrayOutputStream
import java.io.File
import java.text.SimpleDateFormat
import java.util.Locale

/** Finds photos taken during a drive. Everything stays on the phone. */
object Photos {
    fun permissions(): Array<String> = when {
        Build.VERSION.SDK_INT >= 34 -> arrayOf(
            Manifest.permission.READ_MEDIA_IMAGES, "android.permission.READ_MEDIA_VISUAL_USER_SELECTED")
        Build.VERSION.SDK_INT >= 33 -> arrayOf(Manifest.permission.READ_MEDIA_IMAGES)
        else -> arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE)
    }

    fun has(c: Context): Boolean = permissions().any {
        c.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
    }

    /** Photos from a while before the drive to a while after, newest last, with small thumbnails. */
    fun find(c: Context, start: Long, end: Long): List<Map<String, Any>> {
        if (!has(c)) return emptyList()
        // Half an hour before the drive, to catch pictures taken while waiting in the car.
        val from = start - 30 * 60_000
        val to = end + 30 * 60_000
        val out = ArrayList<Map<String, Any>>()
        val columns = arrayOf(
            MediaStore.Images.Media._ID, MediaStore.Images.Media.DATE_TAKEN, MediaStore.Images.Media.DATE_ADDED)
        val where = "(${MediaStore.Images.Media.DATE_TAKEN} BETWEEN ? AND ?) OR " +
            "((${MediaStore.Images.Media.DATE_TAKEN} IS NULL OR ${MediaStore.Images.Media.DATE_TAKEN} = 0) " +
            "AND ${MediaStore.Images.Media.DATE_ADDED} BETWEEN ? AND ?)"
        val args = arrayOf(from.toString(), to.toString(), (from / 1000).toString(), (to / 1000).toString())
        c.contentResolver.query(
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI, columns, where, args,
            "${MediaStore.Images.Media.DATE_ADDED} ASC"
        )?.use { cursor ->
            while (cursor.moveToNext() && out.size < 30) {
                val id = cursor.getLong(0)
                val taken = cursor.getLong(1)
                val time = if (taken > 0) taken else cursor.getLong(2) * 1000
                val uri = ContentUris.withAppendedId(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, id)
                val thumb = jpeg(c, uri.toString(), 320, 80) ?: continue
                out.add(mapOf("uri" to uri.toString(), "time" to time, "thumb" to thumb))
            }
        }
        return out.sortedBy { it["time"] as Long }
    }

    /** A JPEG of the photo, no larger than [max] pixels on its longest side, turned upright. */
    fun jpeg(c: Context, uri: String, max: Int, quality: Int = 88): ByteArray? = try {
        val u = android.net.Uri.parse(uri)
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        c.contentResolver.openInputStream(u)?.use { BitmapFactory.decodeStream(it, null, bounds) }
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / (sample * 2) >= max) sample *= 2
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        var bitmap = c.contentResolver.openInputStream(u)?.use { BitmapFactory.decodeStream(it, null, options) }
        if (bitmap != null) {
            val orientation = c.contentResolver.openInputStream(u)?.use {
                ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)
            } ?: ExifInterface.ORIENTATION_NORMAL
            val degrees = when (orientation) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                else -> 0f
            }
            if (degrees != 0f) {
                bitmap = Bitmap.createBitmap(
                    bitmap, 0, 0, bitmap.width, bitmap.height, Matrix().apply { postRotate(degrees) }, true)
            }
            val stream = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.JPEG, quality, stream)
            stream.toByteArray()
        } else null
    } catch (e: Exception) {
        null
    }

    /**
     * True only when this build's manifest declares the gallery permission. A Play build can drop
     * those lines from the manifest; the app then hides the "find automatically" option.
     */
    fun autoAvailable(c: Context): Boolean = try {
        val info = c.packageManager.getPackageInfo(c.packageName, PackageManager.GET_PERMISSIONS)
        val declared = info.requestedPermissions ?: emptyArray()
        permissions().any { it in declared }
    } catch (e: Exception) {
        false
    }

    // ---- Photos the person picks by hand. Copied into the app, so they stay with the drive. ----

    private fun journalRoot(c: Context) = File(c.filesDir, "journal")
    private fun journal(c: Context, start: Long) = File(journalRoot(c), "$start")

    /** When the picture was taken, from its own date stamp. Null if it has none. */
    private fun takenAt(c: Context, uri: Uri): Long? = try {
        c.contentResolver.openInputStream(uri)?.use {
            ExifInterface(it).getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL)
        }?.let { SimpleDateFormat("yyyy:MM:dd HH:mm:ss", Locale.US).parse(it)?.time }
    } catch (e: Exception) {
        null
    }

    /**
     * Saves the chosen pictures with the drive, at a manageable size and the right way up. The
     * copy has no location data in it. A picture with no date stamp is placed at the drive's start.
     * Returns how many were saved.
     */
    fun saveToJournal(c: Context, start: Long, uris: List<Uri>): Int {
        val dir = journal(c, start).apply { mkdirs() }
        var saved = 0
        for (u in uris) {
            if ((dir.listFiles()?.size ?: 0) >= 60) break
            val bytes = jpeg(c, u.toString(), 1600) ?: continue
            val time = takenAt(c, u) ?: start
            File(dir, "$time-${System.nanoTime()}.jpg").writeBytes(bytes)
            saved++
        }
        return saved
    }

    fun journalPhotos(c: Context, start: Long): List<Map<String, Any>> =
        (journal(c, start).listFiles() ?: emptyArray()).sortedBy { it.name }.mapNotNull { f ->
            val time = f.name.substringBefore('-').toLongOrNull() ?: return@mapNotNull null
            val uri = Uri.fromFile(f).toString()
            val thumb = jpeg(c, uri, 320, 80) ?: return@mapNotNull null
            mapOf("uri" to uri, "time" to time, "thumb" to thumb)
        }

    /** Deletes one hand-picked picture. Only files inside our own journal folder are touched. */
    fun removeFromJournal(c: Context, uri: String) {
        val file = File(Uri.parse(uri).path ?: return).canonicalFile
        if (file.path.startsWith(journalRoot(c).canonicalPath + File.separator)) file.delete()
    }

    fun clearJournal(c: Context, start: Long) {
        journal(c, start).deleteRecursively()
    }

    fun clearAllJournals(c: Context) {
        journalRoot(c).deleteRecursively()
    }

    /**
     * Hand-picked journal photos for a backup, newest drives first, until [budget] bytes are used.
     * Returns the files and how many were left out.
     */
    fun backupFiles(c: Context, budget: Long): Pair<List<Pair<String, File>>, Int> {
        val out = ArrayList<Pair<String, File>>()
        var used = 0L
        var left = 0
        val drives = (journalRoot(c).listFiles() ?: emptyArray())
            .filter { it.isDirectory && it.name.toLongOrNull() != null }
            .sortedByDescending { it.name.toLong() }
        for (dir in drives) {
            for (f in (dir.listFiles() ?: emptyArray()).sortedBy { it.name }) {
                if (used + f.length() <= budget) {
                    used += f.length()
                    out.add("journal/${dir.name}/${f.name}" to f)
                } else {
                    left++
                }
            }
        }
        return out to left
    }

    /**
     * Adds the journal photos in [dir] (already checked by the backup code) to the ones on this
     * phone. A photo that is already here is left alone.
     */
    fun restoreFrom(c: Context, dir: File) {
        if (dir.isDirectory) {
            dir.copyRecursively(journalRoot(c), overwrite = false) { _, _ -> OnErrorAction.SKIP }
        }
    }
}
