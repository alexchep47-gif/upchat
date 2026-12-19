package com.upchat.app

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.app.Notification
import android.app.NotificationManager
import android.content.pm.ApplicationInfo
import android.content.pm.PackageManager
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothAdapter
import android.net.wifi.WifiManager
import android.os.PowerManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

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
                    "bluetoothOn" -> result.success(bluetoothOn())
                    "askBluetoothOn" -> {
                        try {
                            @Suppress("DEPRECATION")
                            startActivity(Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE))
                        } catch (_: Exception) {}
                        result.success(null)
                    }
                    "wifiLock" -> {
                        wifiLock(call.argument<Boolean>("on") == true)
                        result.success(null)
                    }
                    "appInfo" -> result.success(appInfo())
                    "updateDirectory" -> result.success(updateDirectory().path)
                    "installUpdate" -> installUpdate(call.argument<String>("path"), result)
                    "backgroundShow" -> try {
                        MeshService.show(applicationContext, call.argument<String>("title") ?: "UpChat", call.argument<String>("text") ?: "")
                        result.success(true)
                    } catch (e: Exception) {
                        // Android refused (app in the background): try again when it comes back.
                        result.success(false)
                    }
                    "backgroundHide" -> {
                        MeshService.hide(applicationContext)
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
    }

    private fun bluetoothOn(): Boolean =
        (getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter?.isEnabled == true

    private var multicastLock: WifiManager.MulticastLock? = null

    /** Android drops broadcasts on Wi-Fi unless the app holds this lock: the
     *  hellos of the phones on the same network or hotspot need it. */
    private fun wifiLock(on: Boolean) {
        if (on) {
            if (multicastLock?.isHeld == true) return
            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager ?: return
            multicastLock = wifi.createMulticastLock("upchat-phones").apply {
                setReferenceCounted(false)
                acquire()
            }
        } else {
            multicastLock?.let { if (it.isHeld) it.release() }
            multicastLock = null
        }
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
        return mapOf("serviceRunning" to (MeshService.running != null), "notifications" to shown)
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
