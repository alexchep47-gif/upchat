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

    private var safety: SafetyChannel? = null

    // Results of the contact picker and of the lock permission screen.
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (safety?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    private val debuggable get() = (applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        PhoneMeshBle.register(flutterEngine.dartExecutor.binaryMessenger, this)
        safety = SafetyChannel(this).also { it.register(flutterEngine.dartExecutor.binaryMessenger) }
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
        val ours = installed.signingInfo?.apkContentsSigners.orEmpty().map { sha256(it.toByteArray()) }.toSet()
        // Before Android 13, Android often leaves the signature of a downloaded
        // file empty: read the certificate from the file itself then.
        val theirs = update.signingInfo?.apkContentsSigners.orEmpty().map { sha256(it.toByteArray()) }.toSet()
            .ifEmpty { ApkCertificates.read(file) }
        // Unreadable here: Android's installer checks the signature anyway and
        // refuses an update signed by another key.
        if (theirs.isNotEmpty() && ours.isNotEmpty() && theirs != ours) return "Signature différente : mise à jour refusée."
        if (update.longVersionCode <= installed.longVersionCode) return "Cette version est déjà installée."
        return null
    }
}

private fun sha256(bytes: ByteArray): String =
    java.security.MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

/** Certificates of an APK's v2/v3 signature block (SHA-256 of each signer's certificate). */
internal object ApkCertificates {
    private const val V2 = 0x7109871a
    private const val V3 = -0xfac9740 // 0xf05368c0

    fun read(file: File): Set<String> = try {
        java.io.RandomAccessFile(file, "r").use { f -> parse(f) }
    } catch (_: Exception) {
        emptySet()
    }

    private fun le(b: ByteArray, o: Int) = java.nio.ByteBuffer.wrap(b, o, b.size - o).order(java.nio.ByteOrder.LITTLE_ENDIAN)

    private fun parse(f: java.io.RandomAccessFile): Set<String> {
        // End of central directory: last 22..65557 bytes.
        val tailLen = minOf(f.length(), 65557L).toInt()
        val tail = ByteArray(tailLen)
        f.seek(f.length() - tailLen)
        f.readFully(tail)
        var eocd = -1
        for (i in tailLen - 22 downTo 0) {
            if (tail[i] == 0x50.toByte() && tail[i + 1] == 0x4b.toByte() && tail[i + 2] == 5.toByte() && tail[i + 3] == 6.toByte()) {
                eocd = i; break
            }
        }
        if (eocd < 0) return emptySet()
        val cdOffset = le(tail, eocd + 16).int.toLong() and 0xffffffffL
        val footer = ByteArray(24)
        f.seek(cdOffset - 24)
        f.readFully(footer)
        if (String(footer, 8, 16, Charsets.US_ASCII) != "APK Sig Block 42") return emptySet()
        val size = le(footer, 0).long
        val block = ByteArray((size - 24).toInt())
        f.seek(cdOffset - size)
        f.readFully(block)
        val buf = le(block, 0)
        val found = HashMap<Int, ByteArray>()
        while (buf.remaining() >= 12) {
            val len = buf.long.toInt()
            val id = buf.int
            val value = ByteArray(len - 4)
            buf.get(value)
            found[id] = value
        }
        val value = found[V2] ?: found[V3] ?: return emptySet()
        val out = HashSet<String>()
        val signers = lengthPrefixed(le(value, 0))
        while (signers.remaining() > 0) {
            val signer = lengthPrefixed(signers)
            val signedData = lengthPrefixed(signer)
            lengthPrefixed(signedData) // digests
            val certs = lengthPrefixed(signedData)
            val cert = ByteArray(certs.int)
            certs.get(cert)
            out.add(sha256(cert))
        }
        return out
    }

    private fun lengthPrefixed(b: java.nio.ByteBuffer): java.nio.ByteBuffer {
        val n = b.int
        val slice = b.slice().order(java.nio.ByteOrder.LITTLE_ENDIAN)
        slice.limit(n)
        b.position(b.position() + n)
        return slice
    }
}
