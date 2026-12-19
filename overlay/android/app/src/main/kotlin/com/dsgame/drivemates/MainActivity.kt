package com.dsgame.drivemates

import android.Manifest
import android.bluetooth.BluetoothManager
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.provider.MediaStore
import android.provider.Settings
import android.os.Build
import android.view.WindowManager
import android.os.Looper
import com.google.android.gms.location.LocationCallback
import com.google.android.gms.location.LocationRequest
import com.google.android.gms.location.LocationResult
import com.google.android.gms.location.LocationServices
import com.google.android.gms.location.Priority
import com.google.zxing.integration.android.IntentIntegrator
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

class MainActivity : FlutterActivity() {
    private var pendingScan: MethodChannel.Result? = null
    private var pendingPhoto: MethodChannel.Result? = null
    private val pickCode = 77
    private val saveBackupCode = 78
    private val openBackupCode = 79
    private val journalCode = 80
    private var pendingJournal: MethodChannel.Result? = null
    private var journalStart = 0L
    private var pendingBackup: MethodChannel.Result? = null
    private var backupBytes: ByteArray? = null
    private var backupPassphrase: String? = null
    private var pendingPhotoAccess: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        Voice.init(this)
        Music.register(flutterEngine, this)
        // The same channel name and methods can be implemented in Swift for iPhone.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "drivemates/drive")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setup" -> {
                        // The app passes ask = false when the person declined the explanation.
                        if (call.argument<Boolean>("ask") != false) askPermissions()
                        Drive.startDetection(this)
                        Share.sync(this)
                        result.success(null)
                    }
                    "permissionStatus" -> result.success(
                        mapOf(
                            "location" to (Share.hasLocation(this) &&
                                (Build.VERSION.SDK_INT < 29 || Share.hasBackground(this))),
                            "detection" to needed().all {
                                checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED
                            }
                        )
                    )
                    "appSettings" -> {
                        startActivity(
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                                .setData(Uri.parse("package:$packageName"))
                        )
                        result.success(null)
                    }
                    "openUrl" -> {
                        val uri = Uri.parse(call.argument<String>("url") ?: "")
                        if (uri.scheme == "https") {
                            try {
                                startActivity(Intent(Intent.ACTION_VIEW, uri))
                                result.success(true)
                            } catch (e: Exception) {
                                result.success(false)
                            }
                        } else {
                            result.success(false)
                        }
                    }
                    "state" -> result.success(
                        mapOf(
                            "status" to Drive.load(this).status.name,
                            "detecting" to Drive.prefs(this).getBoolean("detecting", false),
                            "car" to Drive.prefs(this).getString("carName", null),
                            "log" to Drive.history(this),
                            "sharing" to (Share.enabled(this) && Share.hasLocation(this) && Share.hasBackground(this)),
                            "shareStatus" to Drive.prefs(this).getString("shareStatus", null),
                            "canRecord" to (Share.hasLocation(this) && Share.hasBackground(this)),
                            "recordDrives" to Trips.recording(this)
                        )
                    )
                    "devices" -> result.success(pairedDevices())
                    "fuelConfig" -> {
                        FuelLogger.configure(
                            this,
                            call.argument<Boolean>("enabled") ?: false,
                            call.argument<Double>("price") ?: 0.0,
                            call.argument<String>("fuel") ?: "petrol",
                            call.argument<Double>("engine") ?: 0.0,
                            call.argument<Boolean>("shareEco") ?: false
                        )
                        result.success(null)
                    }
                    "findFuel" -> {
                        try {
                            startActivity(
                                android.content.Intent(
                                    android.content.Intent.ACTION_VIEW,
                                    android.net.Uri.parse("geo:0,0?q=petrol%20station")
                                )
                            )
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "fuelTrips" -> result.success(FuelLogger.trips(this))
                    "fuelDelete" -> {
                        FuelLogger.delete(this, (call.argument<Number>("t0") ?: 0).toLong())
                        result.success(null)
                    }
                    "obd" -> result.success(Obd.info(this))
                    "obdForget" -> {
                        Obd.forget(this)
                        result.success(null)
                    }
                    "obdChoose" -> {
                        Obd.choose(this, call.argument<String>("name"), call.argument<String>("address"), call.argument<String>("mode"))
                        result.success(null)
                    }
                    "obdScan" -> Obd.worker.execute {
                        try {
                            val found = ObdBle.scan(applicationContext, 8000)
                            runOnUiThread { result.success(found) }
                        } catch (e: SecurityException) {
                            runOnUiThread { result.error("obd", "Allow 'Nearby devices' for DriveMates in Android's app settings.", null) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("obd", e.message ?: "Could not scan", null) }
                        }
                    }
                    "obdRead" -> Obd.worker.execute {
                        try {
                            val reading = Obd.read(applicationContext).toString()
                            runOnUiThread { result.success(reading) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("obd", e.message ?: "Could not read the car", null) }
                        }
                    }
                    "setCar" -> {
                        Drive.prefs(this).edit()
                            .putString("carAddress", call.argument<String>("address"))
                            .putString("carName", call.argument<String>("name"))
                            .putBoolean("carConnected", false)
                            .apply()
                        result.success(null)
                    }
                    "test" -> {
                        Drive.handle(this, Event.VEHICLE_EXIT)
                        Drive.prefs(this).edit()
                            .putString("status", "IDLE").putString("endedStatus", "IDLE")
                            .putBoolean("carConnected", false).apply()
                        Drive.handle(this, Event.VEHICLE_ENTER)
                        result.success(null)
                    }
                    "end" -> { Drive.handle(this, Event.CAR_DISCONNECTED); result.success(null) }
                    "getSecret" -> try {
                        result.success(SecureStore.get(this, call.argument<String>("key")!!))
                    } catch (e: Exception) {
                        result.error("secure", e.message, null)
                    }
                    "putSecret" -> try {
                        SecureStore.put(this, call.argument<String>("key")!!, call.argument<String>("value")!!)
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("secure", e.message, null)
                    }
                    "scan" -> {
                        pendingScan?.success(null)
                        pendingScan = result
                        IntentIntegrator(this)
                            .setDesiredBarcodeFormats(IntentIntegrator.QR_CODE)
                            .setPrompt("Scan your friend's invite code")
                            .setBeepEnabled(false)
                            .setOrientationLocked(false)
                            .initiateScan()
                    }
                    "shareOn" -> result.success(shareOn())
                    "ghost" -> {
                        Drive.prefs(this).edit().putBoolean("sharing", false).remove("shareStatus").apply()
                        Share.sync(this)
                        background(result) { Share.withdraw(applicationContext); null }
                    }
                    "withdraw" -> {
                        val key = call.argument<String>("publicKey")
                        background(result) { Share.withdraw(applicationContext, key); null }
                    }
                    "friendLocations" -> background(result) { Share.fetch(applicationContext) }
                    "testServer" -> background(result) { Share.testServer(); "Server works" }
                    "myLocation" -> {
                        val p = Drive.prefs(this)
                        val lat = p.getString("myLat", null)?.toDouble()
                        val lon = p.getString("myLon", null)?.toDouble()
                        result.success(
                            if (lat != null && lon != null) mapOf(
                                "lat" to lat, "lon" to lon,
                                "bearing" to p.getFloat("myBearing", 0f).toDouble(),
                                "accuracy" to p.getFloat("myAccuracy", 0f).toDouble(),
                                "speed" to p.getFloat("mySpeed", -1f).toDouble(),
                                "time" to p.getLong("myTime", 0L)
                            ) else null
                        )
                    }
                    "locate" -> locate(result)
                    "trackStart" -> result.success(trackStart())
                    "trackStop" -> {
                        trackWanted = false
                        stopTracking()
                        result.success(null)
                    }
                    "navStart" -> if (!Share.hasLocation(this)) {
                        result.error("nav", "Allow precise location first.", null)
                    } else {
                        Share.startNav(
                            this, call.argument<String>("name")!!,
                            call.argument<Double>("lat")!!, call.argument<Double>("lon")!!,
                            call.argument<Number>("eta")!!.toLong(),
                            call.argument<Number>("seconds")!!.toLong(),
                            call.argument<Boolean>("share")!!,
                            call.argument<Number>("etaFree")?.toLong() ?: 0L
                        )
                        result.success(null)
                    }
                    "navUpdate" -> {
                        Drive.prefs(this).edit().putLong("eta", call.argument<Number>("eta")!!.toLong())
                            .putLong("etaFree", call.argument<Number>("etaFree")?.toLong() ?: 0L).apply()
                        result.success(null)
                    }
                    "navStop" -> { Share.stopNav(this); result.success(null) }
                    "keepAwake" -> {
                        val flag = WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                        if (call.argument<Boolean>("on") == true) window.addFlags(flag) else window.clearFlags(flag)
                        result.success(null)
                    }
                    "extras" -> result.success(
                        mapOf(
                            "alerts" to Alerts.enabled(this),
                            "shareSpeed" to Drive.prefs(this).getBoolean("shareSpeed", false),
                            "homeSet" to Drive.prefs(this).contains("homeLat"),
                            "nightMap" to Drive.prefs(this).getBoolean("nightMap", false),
                            "recordDrives" to Trips.recording(this),
                            "liveAlways" to Share.alwaysLive(this),
                            "voiceOn" to Voice.on(this),
                            "voiceName" to Voice.chosen(this)
                        )
                    )
                    "setOption" -> {
                        val name = call.argument<String>("name")!!
                        if (name in listOf("alerts", "shareSpeed", "nightMap", "recordDrives", "liveAlways", "voiceOn")) {
                            Drive.prefs(this).edit().putBoolean(name, call.argument<Boolean>("value")!!).apply()
                            Share.sync(this)
                        }
                        result.success(null)
                    }
                    "setHome" -> result.success(Home.set(this))
                    "getHome" -> result.success(Home.get(this))
                    "setHomeAt" -> {
                        Home.setAt(this, call.argument<Double>("lat")!!, call.argument<Double>("lon")!!)
                        result.success(null)
                    }
                    "notificationSettings" -> {
                        LocationService.createChannel(this)
                        startActivity(
                            Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS)
                                .putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                                .putExtra(Settings.EXTRA_CHANNEL_ID, LocationService.CHANNEL)
                        )
                        result.success(null)
                    }
                    "clearTrips" -> { Trips.clear(this); result.success(null) }
                    "drives" -> result.success(Trips.history(this))
                    "photoAccess" -> result.success(Photos.has(this))
                    "askPhotos" -> {
                        if (Photos.has(this)) result.success(true) else {
                            pendingPhotoAccess?.success(false)
                            pendingPhotoAccess = result
                            requestPermissions(Photos.permissions(), 88)
                        }
                    }
                    "drivePhotos" -> background(result) {
                        Photos.find(this, call.argument<Number>("start")!!.toLong(), call.argument<Number>("end")!!.toLong())
                    }
                    "photoImage" -> background(result) { Photos.jpeg(this, call.argument<String>("uri")!!, 1600) }
                    "photoAutoAvailable" -> result.success(Photos.autoAvailable(this))
                    "journalPhotos" -> {
                        val start = call.argument<Number>("start")!!.toLong()
                        background(result) { Photos.journalPhotos(this, start) }
                    }
                    "pickJournalPhotos" -> pickJournalPhotos(call.argument<Number>("start")!!.toLong(), result)
                    "removeJournalPhoto" -> {
                        Photos.removeFromJournal(this, call.argument<String>("uri")!!)
                        result.success(null)
                    }
                    "openAppSettings" -> {
                        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                        result.success(null)
                    }
                    "allRoutes" -> background(result) { Trips.allRoutes(this) }
                    "driveRoute" -> result.success(Trips.route(this, call.argument<Number>("start")!!.toLong()))
                    "deleteDrive" -> {
                        Trips.delete(this, call.argument<Number>("start")!!.toLong())
                        result.success(null)
                    }
                    "allowRecording" -> result.success(askLocation() ?: "Location is allowed all the time.")
                    "pickPhoto" -> pickPhoto(result)
                    "savePhoto" -> try {
                        Profiles.savePhoto(this, call.argument<ByteArray>("bytes")!!)
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("photo", e.message ?: "Could not save that picture", null)
                    }
                    "removePhoto" -> { Profiles.removePhoto(this); result.success(null) }
                    "myProfile" -> result.success(Profiles.mine(this))
                    "setProfile" -> {
                        Profiles.set(
                            this, call.argument<String>("carType")!!, call.argument<String>("carModel")!!,
                            call.argument<Number>("carColour")!!.toLong(),
                            call.argument<Boolean>("shareStats")!!
                        )
                        result.success(null)
                    }
                    "setGarage" -> try {
                        Profiles.setGarage(
                            this, call.argument<String>("json")!!, call.argument<Int>("selected")!!
                        )
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("garage", e.message, null)
                    }
                    "syncProfiles" -> background(result) {
                        Profiles.sync(applicationContext)
                        // Shared places must never stop profiles from working.
                        try {
                            Places.sync(applicationContext)
                        } catch (e: Exception) {
                            Drive.log(applicationContext, "Shared places: ${e.message}")
                        }
                        null
                    }
                    "places" -> try {
                        result.success(mapOf("mine" to Places.mine(this), "friends" to Places.cached(this)))
                    } catch (e: Exception) {
                        result.error("places", e.message, null)
                    }
                    "setPlaces" -> try {
                        Places.set(this, call.argument<String>("json")!!)
                        result.success(null) // Saved here; friends get it when the phone is online.
                        Share.worker.execute {
                            try {
                                Places.sync(applicationContext)
                            } catch (e: Exception) {
                                // Offline: it is sent on the next sync.
                            }
                        }
                    } catch (e: Exception) {
                        result.error("places", e.message, null)
                    }
                    // Reads saved files only, so it does not wait behind network work.
                    "friendProfiles" -> try {
                        result.success(Profiles.cached(this))
                    } catch (e: Exception) {
                        result.error("profile", e.message, null)
                    }
                    "forgetProfile" -> {
                        Profiles.forget(this, call.argument<String>("publicKey")!!)
                        Places.forget(this, call.argument<String>("publicKey")!!)
                        result.success(null)
                    }
                    "exportBackup" -> {
                        val passphrase = call.argument<String>("passphrase")!!
                        pendingBackup?.success(false)
                        pendingBackup = result
                        Share.worker.execute {
                            try {
                                val bytes = Backup.create(applicationContext, passphrase)
                                runOnUiThread {
                                    backupBytes = bytes
                                    val name = "drivemates-backup-" +
                                        java.text.SimpleDateFormat("yyyy-MM-dd", java.util.Locale.UK)
                                            .format(java.util.Date()) + ".dmbackup"
                                    val save = Intent(Intent.ACTION_CREATE_DOCUMENT)
                                        .addCategory(Intent.CATEGORY_OPENABLE)
                                        .setType("application/octet-stream")
                                        .putExtra(Intent.EXTRA_TITLE, name)
                                    try {
                                        startActivityForResult(save, saveBackupCode)
                                    } catch (e: Exception) {
                                        backupBytes = null
                                        pendingBackup = null
                                        result.error("backup", "No file saver found on this phone.", null)
                                    }
                                }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    pendingBackup = null
                                    result.error("backup", e.message ?: "Could not make the backup", null)
                                }
                            }
                        }
                    }
                    "importBackup" -> {
                        backupPassphrase = call.argument<String>("passphrase")!!
                        pendingBackup?.success(false)
                        pendingBackup = result
                        val open = Intent(Intent.ACTION_OPEN_DOCUMENT)
                            .addCategory(Intent.CATEGORY_OPENABLE).setType("*/*")
                        try {
                            startActivityForResult(open, openBackupCode)
                        } catch (e: Exception) {
                            backupPassphrase = null
                            pendingBackup = null
                            result.error("backup", "No file picker found on this phone.", null)
                        }
                    }
                    "setCareReminders" -> try {
                        CareReminders.set(this, call.argument<String>("json")!!)
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("care", e.message, null)
                    }
                    "shareText" -> try {
                        val send = Intent(Intent.ACTION_SEND)
                            .setType("text/plain")
                            .putExtra(Intent.EXTRA_TEXT, call.argument<String>("text")!!)
                        startActivity(Intent.createChooser(send, "Share drive"))
                        result.success(null)
                    } catch (e: Exception) {
                        result.error("share", e.message, null)
                    }
                    "convoyJoin" -> if (!Share.enabled(this) || !Share.hasLocation(this)) {
                        result.error("convoy", "Turn on location sharing to drive in a convoy.", null)
                    } else {
                        Share.joinConvoy(
                            this, call.argument<String>("id")!!, call.argument<String>("name")!!,
                            call.argument<Double>("lat")!!, call.argument<Double>("lon")!!,
                            call.argument<List<String>>("members")!!
                        )
                        result.success(null)
                    }
                    "convoyLeave" -> { Share.leaveConvoy(this); result.success(null) }
                    "convoyState" -> result.success(Share.convoy(this)?.toString())
                    "voiceList" -> result.success(Voice.list())
                    "voiceStatus" -> result.success(Voice.status())
                    "voiceDiagnose" -> result.success(Voice.diagnose())
                    "voiceProbe" -> Thread { result.success(Voice.probe()) }.start()
                    "voiceSet" -> result.success(Voice.choose(this, call.argument<String>("name")!!))
                    "voiceSpeak" -> {
                        val text = call.argument<String>("text")!!
                        val spoken = (Voice.on(this) || call.argument<Boolean>("force") == true) && Voice.speak(this, text)
                        result.success(spoken)
                    }
                    "voiceStop" -> { Voice.stop(); result.success(null) }
                    "voiceSettings" -> {
                        try {
                            startActivity(Intent("com.android.settings.TTS_SETTINGS").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        } catch (e: Exception) {
                            startActivity(Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        }
                        result.success(null)
                    }
                    "poke" -> {
                        if (!Share.enabled(this) || !Share.hasBackground(this) || !Share.hasLocation(this)) {
                            result.error("poke", "Turn on location sharing to send pokes.", null)
                        } else {
                            Pokes.send(this, call.argument<String>("publicKey")!!, call.argument<String>("type")!!)
                            Share.sync(this)
                            result.success(null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    // ---- Following on the map --------------------------------------------------------------
    // The map used to ask for a brand new position every second. Each ask switches the GPS on and
    // off, which makes the phone's location icon flash in the status bar. One steady request does
    // the same job and keeps the icon steady. It runs only while the map is following you and the
    // app is on screen.
    private var trackCallback: LocationCallback? = null
    private var trackWanted = false

    private fun trackStart(): Boolean {
        trackWanted = true
        if (!Share.hasLocation(this)) return false
        if (trackCallback != null) return true
        val callback = object : LocationCallback() {
            override fun onLocationResult(result: LocationResult) {
                result.lastLocation?.let { saveLocation(this@MainActivity, it) }
            }
        }
        return try {
            LocationServices.getFusedLocationProviderClient(this).requestLocationUpdates(
                LocationRequest.Builder(Priority.PRIORITY_HIGH_ACCURACY, 1_000L)
                    .setMinUpdateIntervalMillis(500L).build(),
                callback, Looper.getMainLooper()
            )
            trackCallback = callback
            true
        } catch (e: SecurityException) {
            false
        }
    }

    private fun stopTracking() {
        trackCallback?.let { LocationServices.getFusedLocationProviderClient(this).removeLocationUpdates(it) }
        trackCallback = null
    }

    override fun onPause() {
        stopTracking() // Nothing is followed while the app is off screen.
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        if (trackWanted) trackStart()
    }

    /** One fresh position, used to plan a route. */
    private fun locate(result: MethodChannel.Result) {
        if (!Share.hasLocation(this)) {
            requestPermissions(
                arrayOf(
                    Manifest.permission.ACCESS_FINE_LOCATION,
                    Manifest.permission.ACCESS_COARSE_LOCATION
                ), 2
            )
            result.error("location", "Allow precise location, then try again.", null)
            return
        }
        try {
            LocationServices.getFusedLocationProviderClient(this)
                .getCurrentLocation(Priority.PRIORITY_HIGH_ACCURACY, null)
                .addOnSuccessListener {
                    if (it == null) {
                        result.error("location", "No GPS position yet.", null)
                    } else {
                        saveLocation(this, it)
                        result.success(null)
                    }
                }
                .addOnFailureListener { result.error("location", "No GPS position.", null) }
        } catch (e: SecurityException) {
            result.error("location", "Location permission missing.", null)
        }
    }

    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        Share.worker.execute {
            try {
                val value = work()
                runOnUiThread { result.success(value) }
            } catch (e: Exception) {
                runOnUiThread { result.error("server", e.message ?: "Could not reach the server", null) }
            }
        }
    }

    /**
     * Android requires location first, then "Allow all the time" as a separate request.
     * Returns what the person still needs to do, or null when everything is allowed.
     */
    private fun askLocation(): String? {
        if (!Share.hasLocation(this)) {
            requestPermissions(
                arrayOf(
                    Manifest.permission.ACCESS_FINE_LOCATION,
                    Manifest.permission.ACCESS_COARSE_LOCATION
                ), 2
            )
            return "Allow precise location, then tap the button again."
        }
        if (Build.VERSION.SDK_INT >= 29 && !Share.hasBackground(this)) {
            requestPermissions(arrayOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION), 3)
            return "Choose 'Allow all the time', then tap the button again."
        }
        Share.sync(this)
        return null
    }

    private fun shareOn(): String {
        askLocation()?.let { return it }
        Drive.prefs(this).edit().putBoolean("sharing", true).apply()
        Share.sync(this)
        return "Sharing on"
    }

    /** Android's own picker, so the app needs no access to your gallery. */
    private fun pickPhoto(result: MethodChannel.Result) {
        pendingPhoto?.success(null)
        pendingPhoto = result
        val intent = if (Build.VERSION.SDK_INT >= 33) {
            Intent(MediaStore.ACTION_PICK_IMAGES)
        } else {
            Intent(Intent.ACTION_GET_CONTENT).setType("image/*")
        }
        try {
            startActivityForResult(intent, pickCode)
        } catch (e: Exception) {
            pendingPhoto = null
            result.error("photo", "No photo picker found.", null)
        }
    }

    /** Android's own picker (several pictures at once), so no gallery permission is needed. */
    private fun pickJournalPhotos(start: Long, result: MethodChannel.Result) {
        pendingJournal?.success(0)
        pendingJournal = result
        journalStart = start
        val intent = if (Build.VERSION.SDK_INT >= 33) {
            Intent(MediaStore.ACTION_PICK_IMAGES).putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, 20)
        } else {
            Intent(Intent.ACTION_GET_CONTENT).setType("image/*").putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        try {
            startActivityForResult(intent, journalCode)
        } catch (e: Exception) {
            pendingJournal = null
            result.error("photo", "No photo picker found.", null)
        }
    }

    /** Reads the chosen picture at a manageable size, the right way up. */
    private fun readPhoto(uri: Uri): ByteArray {
        val bitmap = if (Build.VERSION.SDK_INT >= 28) {
            ImageDecoder.decodeBitmap(ImageDecoder.createSource(contentResolver, uri)) { decoder, info, _ ->
                val longest = maxOf(info.size.width, info.size.height)
                if (longest > 1600) decoder.setTargetSampleSize((longest + 1599) / 1600)
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            }
        } else {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            contentResolver.openInputStream(uri)!!.use { BitmapFactory.decodeStream(it, null, bounds) }
            val options = BitmapFactory.Options().apply {
                inSampleSize = (maxOf(bounds.outWidth, bounds.outHeight) + 1599) / 1600
            }
            contentResolver.openInputStream(uri)!!.use { BitmapFactory.decodeStream(it, null, options) }!!
        }
        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.JPEG, 92, out)
        return out.toByteArray()
    }

    @Deprecated("Deprecated in Java")
    override fun onDestroy() {
        Voice.shutdown()
        super.onDestroy()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == pickCode) {
            val result = pendingPhoto ?: return
            pendingPhoto = null
            val uri = data?.data
            if (resultCode != RESULT_OK || uri == null) {
                result.success(null)
            } else {
                background(result) { readPhoto(uri) }
            }
            return
        }
        if (requestCode == journalCode) {
            val result = pendingJournal ?: return
            pendingJournal = null
            val uris = buildList {
                val clip = data?.clipData
                if (clip != null) {
                    for (i in 0 until clip.itemCount) add(clip.getItemAt(i).uri)
                } else {
                    data?.data?.let { add(it) }
                }
            }
            if (resultCode != RESULT_OK || uris.isEmpty()) {
                result.success(0)
            } else {
                val start = journalStart
                background(result) { Photos.saveToJournal(this, start, uris) }
            }
            return
        }
        if (requestCode == saveBackupCode || requestCode == openBackupCode) {
            val result = pendingBackup ?: return
            pendingBackup = null
            val uri = data?.data
            if (resultCode != RESULT_OK || uri == null) {
                backupBytes = null
                backupPassphrase = null
                result.success(false)
            } else if (requestCode == saveBackupCode) {
                val bytes = backupBytes
                backupBytes = null
                background(result) {
                    contentResolver.openOutputStream(uri, "wt")!!.use { it.write(bytes!!) }
                    true
                }
            } else {
                val passphrase = backupPassphrase ?: ""
                backupPassphrase = null
                background(result) {
                    val file = ByteArrayOutputStream()
                    contentResolver.openInputStream(uri)!!.use { input ->
                        val chunk = ByteArray(8192)
                        while (true) {
                            val n = input.read(chunk)
                            if (n < 0) break
                            file.write(chunk, 0, n)
                            check(file.size() <= Backup.MAX_FILE) { "That is not a DriveMates backup." }
                        }
                    }
                    Backup.restore(applicationContext, file.toByteArray(), passphrase)
                    // The keys have changed, so close the app. It starts fresh when opened again.
                    android.os.Handler(android.os.Looper.getMainLooper()).postDelayed({
                        finishAndRemoveTask()
                        android.os.Process.killProcess(android.os.Process.myPid())
                    }, 1500)
                    true
                }
            }
            return
        }
        val scan = IntentIntegrator.parseActivityResult(requestCode, resultCode, data)
        if (scan != null) {
            pendingScan?.success(scan.contents)
            pendingScan = null
        } else {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    private fun needed(): List<String> = buildList {
        if (Build.VERSION.SDK_INT >= 29) add(Manifest.permission.ACTIVITY_RECOGNITION)
        if (Build.VERSION.SDK_INT >= 31) add(Manifest.permission.BLUETOOTH_CONNECT)
        if (Build.VERSION.SDK_INT >= 31) add(Manifest.permission.BLUETOOTH_SCAN)
        if (Build.VERSION.SDK_INT >= 33) add(Manifest.permission.POST_NOTIFICATIONS)
    }

    private fun askPermissions() {
        val missing = needed().filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
        if (missing.isNotEmpty()) requestPermissions(missing.toTypedArray(), 1)
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        if (code == 88) {
            pendingPhotoAccess?.success(Photos.has(this))
            pendingPhotoAccess = null
            return
        }
        Drive.startDetection(this)
    }

    private fun pairedDevices(): List<Map<String, String>> = try {
        getSystemService(BluetoothManager::class.java).adapter?.bondedDevices
            ?.map { mapOf("name" to (it.name ?: it.address), "address" to it.address) }
            ?: emptyList()
    } catch (e: SecurityException) {
        emptyList()
    }
}
