package com.upchat.app

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.app.Notification
import android.app.NotificationManager
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.os.PowerManager
import android.hardware.GeomagneticField
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val main = Handler(Looper.getMainLooper())

    // The app keeps running when this window is closed (see UpChatEngine).
    override fun provideFlutterEngine(context: Context): FlutterEngine = UpChatEngine.get(context)
    override fun shouldDestroyEngineWithHost(): Boolean = false

    private val debuggable get() = (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        PhoneMeshBle.register(flutterEngine.dartExecutor.binaryMessenger, this)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "upchat/platform")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "sdkInt" -> result.success(Build.VERSION.SDK_INT)
                    "discoverRadios" -> {
                        val timeout = (call.argument<Int>("timeoutMs") ?: 4000).coerceIn(1000, 15000)
                        val service = when (call.argument<String>("service")) {
                            "_meshcore._tcp" -> "_meshcore._tcp"
                            else -> "_meshtastic._tcp"
                        }
                        discoverRadios(service, timeout.toLong()) { list -> result.success(list) }
                    }
                    "appInfo" -> result.success(appInfo())
                    "updateDirectory" -> result.success(updateDirectory().path)
                    "installUpdate" -> installUpdate(call.argument<String>("path"), result)
                    "backgroundShow" -> try {
                        RadioService.show(applicationContext, call.argument<String>("title") ?: "UpChat", call.argument<String>("text") ?: "")
                        result.success(true)
                    } catch (e: Exception) {
                        // Android refused (app in the background): try again when it comes back.
                        result.success(false)
                    }
                    "backgroundHide" -> {
                        RadioService.hide(applicationContext)
                        result.success(null)
                    }
                    "batteryUnrestricted" -> result.success(batteryUnrestricted())
                    "askBatteryUnrestricted" -> {
                        askBatteryUnrestricted()
                        result.success(null)
                    }
                    // Test hooks (debug builds only): what the background service shows,
                    // and closing the window like a swipe away from the recent apps.
                    "testBackgroundState" -> if (debuggable) result.success(backgroundState()) else result.notImplemented()
                    "testCloseWindow" -> if (debuggable) {
                        result.success(null)
                        main.post { finishAndRemoveTask() }
                    } else result.notImplemented()
                    else -> result.notImplemented()
                }
            }
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "upchat/heading")
            .setStreamHandler(HeadingStream())
    }

    /**
     * Where the top of the phone points, in degrees from true north (from
     * magnetic north when no position is given), from the rotation-vector
     * sensor. Emits [heading, accuracy] where accuracy is 0 (unreliable) to 3.
     */
    private inner class HeadingStream : EventChannel.StreamHandler, SensorEventListener {
        private var sink: EventChannel.EventSink? = null
        private var declination = 0f
        private var accuracy = 0
        private var last = Float.NaN
        private val matrix = FloatArray(9)
        private val orientation = FloatArray(3)
        private val sensors get() = getSystemService(Context.SENSOR_SERVICE) as? SensorManager

        override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
            val sm = sensors
            val sensor = sm?.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
            if (sm == null || sensor == null) {
                events.error("NO_SENSOR", "Ce téléphone n’a pas de boussole.", null)
                events.endOfStream()
                return
            }
            val args = arguments as? Map<*, *>
            val lat = (args?.get("lat") as? Number)?.toFloat()
            val lon = (args?.get("lon") as? Number)?.toFloat()
            declination = if (lat != null && lon != null) {
                GeomagneticField(lat, lon, 0f, System.currentTimeMillis()).declination
            } else 0f
            sink = events
            last = Float.NaN
            sm.registerListener(this, sensor, SensorManager.SENSOR_DELAY_UI)
        }

        override fun onCancel(arguments: Any?) {
            sensors?.unregisterListener(this)
            sink = null
        }

        override fun onAccuracyChanged(sensor: Sensor?, value: Int) {
            accuracy = value
        }

        override fun onSensorChanged(event: SensorEvent) {
            SensorManager.getRotationMatrixFromVector(matrix, event.values)
            SensorManager.getOrientation(matrix, orientation)
            var deg = Math.toDegrees(orientation[0].toDouble()).toFloat() + declination
            deg = ((deg % 360f) + 360f) % 360f
            // Skip jitter below half a degree to spare the UI.
            if (!last.isNaN()) {
                val delta = Math.abs(((deg - last + 540f) % 360f) - 180f)
                if (delta < 0.5f) return
            }
            last = deg
            sink?.success(listOf(deg.toDouble(), accuracy))
        }
    }

    /**
     * Radios on Wi-Fi announce "_meshtastic._tcp" (or "_meshcore._tcp") over mDNS. Browse for
     * [timeoutMs], resolve each service one after the other (the system
     * resolves one at a time), and answer with host, port and name.
     */
    private fun discoverRadios(service: String, timeoutMs: Long, done: (List<Map<String, Any>>) -> Unit) {
        val nsd = getSystemService(Context.NSD_SERVICE) as? NsdManager
        if (nsd == null) {
            done(emptyList()); return
        }
        val found = mutableListOf<NsdServiceInfo>()
        var finished = false
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
            override fun onServiceFound(info: NsdServiceInfo) {
                main.post { if (found.none { it.serviceName == info.serviceName }) found.add(info) }
            }
            override fun onServiceLost(info: NsdServiceInfo) {}
        }
        try {
            nsd.discoverServices(service, NsdManager.PROTOCOL_DNS_SD, listener)
        } catch (e: Exception) {
            done(emptyList()); return
        }
        main.postDelayed({
            if (finished) return@postDelayed
            finished = true
            try { nsd.stopServiceDiscovery(listener) } catch (_: Exception) {}
            resolveAll(nsd, found.toList(), mutableListOf(), done)
        }, timeoutMs)
    }

    private val resolver = Executors.newSingleThreadExecutor()

    @Suppress("DEPRECATION")
    private fun resolveAll(
        nsd: NsdManager,
        left: List<NsdServiceInfo>,
        out: MutableList<Map<String, Any>>,
        done: (List<Map<String, Any>>) -> Unit,
    ) {
        if (left.isEmpty()) {
            main.post { done(out) }; return
        }
        val head = left.first()
        val rest = left.drop(1)
        var answered = false
        fun next(info: NsdServiceInfo?) {
            if (answered) return
            answered = true
            val host = info?.let { hostOf(it) }
            if (info != null && host != null) {
                out.add(mapOf("host" to host, "port" to info.port, "name" to info.serviceName))
            }
            main.post { resolveAll(nsd, rest, out, done) }
        }
        // A resolve that never answers must not block the others.
        main.postDelayed({ next(null) }, 3000)
        try {
            if (Build.VERSION.SDK_INT >= 34) {
                val cb = object : NsdManager.ServiceInfoCallback {
                    override fun onServiceInfoCallbackRegistrationFailed(errorCode: Int) { main.post { next(null) } }
                    override fun onServiceUpdated(info: NsdServiceInfo) {
                        try { nsd.unregisterServiceInfoCallback(this) } catch (_: Exception) {}
                        main.post { next(info) }
                    }
                    override fun onServiceLost() {}
                    override fun onServiceInfoCallbackUnregistered() {}
                }
                nsd.registerServiceInfoCallback(head, resolver, cb)
            } else {
                nsd.resolveService(head, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) { main.post { next(null) } }
                    override fun onServiceResolved(info: NsdServiceInfo) { main.post { next(info) } }
                })
            }
        } catch (e: Exception) {
            next(null)
        }
    }

    @Suppress("DEPRECATION")
    private fun hostOf(info: NsdServiceInfo): String? {
        val addresses = if (Build.VERSION.SDK_INT >= 34) info.hostAddresses else listOfNotNull(info.host)
        val v4 = addresses.firstOrNull { it is java.net.Inet4Address } ?: addresses.firstOrNull()
        return v4?.hostAddress
    }

    private fun batteryUnrestricted(): Boolean =
        (getSystemService(Context.POWER_SERVICE) as? PowerManager)?.isIgnoringBatteryOptimizations(packageName) ?: true

    /** Android's own dialog: let UpChat run without battery restrictions. */
    @android.annotation.SuppressLint("BatteryLife")
    private fun askBatteryUnrestricted() {
        val direct = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:$packageName"))
        try {
            startActivity(direct)
        } catch (_: ActivityNotFoundException) {
            try { startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)) } catch (_: Exception) {}
        }
    }

    private fun backgroundState(): Map<String, Any?> {
        val manager = getSystemService(NotificationManager::class.java)
        val shown = manager?.activeNotifications.orEmpty().map {
            mapOf(
                "id" to it.id,
                "channel" to it.notification.channelId,
                "title" to it.notification.extras.getCharSequence(Notification.EXTRA_TITLE)?.toString(),
                "text" to it.notification.extras.getCharSequence(Notification.EXTRA_TEXT)?.toString(),
                "foreground" to ((it.notification.flags and Notification.FLAG_FOREGROUND_SERVICE) != 0),
            )
        }
        return mapOf("serviceRunning" to (RadioService.running != null), "notifications" to shown)
    }

    private fun appInfo(): Map<String, Any> {
        val info = packageManager.getPackageInfo(packageName, 0)
        return mapOf(
            "version" to (info.versionName ?: ""),
            "build" to info.longVersionCode,
            "abis" to Build.SUPPORTED_ABIS.toList(),
        )
    }

    private fun updateDirectory(): File = File(cacheDir, "updates").apply { mkdirs() }

    /**
     * Opens Android's installer on a downloaded update, after checking that it is
     * UpChat, signed with the same key, and newer. Android checks the signature
     * again; the user confirms in the system dialog.
     */
    private fun installUpdate(path: String?, result: MethodChannel.Result) {
        val file = path?.let { File(it).canonicalFile }
        if (file == null || !file.isFile || file.parentFile != updateDirectory().canonicalFile) {
            result.error("UPDATE_FILE", "Fichier de mise à jour introuvable.", null)
            return
        }
        val problem = updateProblem(file)
        if (problem != null) {
            file.delete()
            result.error("UPDATE_REJECTED", problem, null)
            return
        }
        if (!packageManager.canRequestPackageInstalls()) {
            // One-time permission: "Allow from this source" for UpChat.
            startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$packageName")))
            result.success("needs_permission")
            return
        }
        val uri = FileProvider.getUriForFile(this, "$packageName.updates", file)
        val intent = Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
        try {
            startActivity(intent)
            result.success("started")
        } catch (_: ActivityNotFoundException) {
            result.error("UPDATE_INSTALLER", "Installateur Android introuvable.", null)
        }
    }

    private fun updateProblem(file: File): String? {
        val flags = PackageManager.GET_SIGNING_CERTIFICATES
        val update = packageManager.getPackageArchiveInfo(file.path, flags)
            ?: return "Fichier de mise à jour illisible."
        if (update.packageName != packageName) return "Ce fichier n’est pas UpChat."
        val installed = packageManager.getPackageInfo(packageName, flags)
        val newSigners = update.signingInfo?.apkContentsSigners?.toSet().orEmpty()
        val ourSigners = installed.signingInfo?.apkContentsSigners?.toSet().orEmpty()
        if (newSigners.isEmpty() || newSigners != ourSigners) return "Signature différente : mise à jour refusée."
        if (update.longVersionCode <= installed.longVersionCode) return "Cette version est déjà installée."
        return null
    }
}
