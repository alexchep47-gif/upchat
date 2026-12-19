package com.upchat.app

import android.app.Activity
import android.app.admin.DeviceAdminReceiver
import android.app.admin.DevicePolicyManager
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.provider.ContactsContract
import android.telephony.SmsManager
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** Lets UpChat lock the screen at the end of an SOS countdown, once the user
 *  allowed it (Android's "device admin" screen, with only this right). */
class SosAdminReceiver : DeviceAdminReceiver()

/**
 * Contacts, battery, SMS, locking and sharing the app, for the Dart side
 * ("upchat/safety").
 */
class SafetyChannel(private val activity: Activity) {
    private var pendingContact: MethodChannel.Result? = null
    private var pendingAdmin: MethodChannel.Result? = null

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "upchat/safety").setMethodCallHandler { call, result ->
            when (call.method) {
                "battery" -> result.success(battery())
                "pickContact" -> pickContact(result)
                "sendSms" -> sendSms(call.argument<List<String>>("numbers").orEmpty(), call.argument<String>("text") ?: "", result)
                "composeSms" -> {
                    val to = call.argument<String>("number") ?: ""
                    val intent = Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:${Uri.encode(to)}"))
                        .putExtra("sms_body", call.argument<String>("text") ?: "")
                    result.success(start(intent))
                }
                "lockAllowed" -> result.success(policy().isAdminActive(admin()))
                "allowLock" -> allowLock(result)
                "lockNow" -> result.success(lockNow())
                "shareApp" -> result.success(shareApp(call.argument<String>("text") ?: ""))
                "call" -> {
                    val number = call.argument<String>("number") ?: ""
                    result.success(start(Intent(Intent.ACTION_DIAL, Uri.parse("tel:${Uri.encode(number)}"))))
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun start(intent: Intent): Boolean = try {
        activity.startActivity(intent)
        true
    } catch (_: ActivityNotFoundException) {
        false
    }

    private fun battery(): Int? {
        val bm = activity.getSystemService(Context.BATTERY_SERVICE) as? BatteryManager ?: return null
        val v = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
        return if (v in 0..100) v else null
    }

    // ---- contacts (Android's own picker: no permission to read all contacts) --

    private fun pickContact(result: MethodChannel.Result) {
        pendingContact?.success(null)
        pendingContact = result
        val intent = Intent(Intent.ACTION_PICK, ContactsContract.CommonDataKinds.Phone.CONTENT_URI)
        try {
            activity.startActivityForResult(intent, PICK_CONTACT)
        } catch (_: ActivityNotFoundException) {
            pendingContact = null
            result.success(null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        when (requestCode) {
            PICK_CONTACT -> {
                val result = pendingContact ?: return true
                pendingContact = null
                val uri = data?.data
                if (resultCode != Activity.RESULT_OK || uri == null) {
                    result.success(null)
                    return true
                }
                try {
                    activity.contentResolver.query(
                        uri,
                        arrayOf(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME, ContactsContract.CommonDataKinds.Phone.NUMBER),
                        null, null, null,
                    )?.use { c ->
                        if (c.moveToFirst()) {
                            result.success(mapOf("name" to (c.getString(0) ?: ""), "phone" to (c.getString(1) ?: "")))
                            return true
                        }
                    }
                } catch (_: Exception) {}
                result.success(null)
                return true
            }
            ALLOW_LOCK -> {
                pendingAdmin?.success(policy().isAdminActive(admin()))
                pendingAdmin = null
                return true
            }
        }
        return false
    }

    // ---- SMS (SEND_SMS, asked from Dart before) --------------------------------

    private fun sendSms(numbers: List<String>, text: String, result: MethodChannel.Result) {
        val sms: SmsManager = if (Build.VERSION.SDK_INT >= 31) {
            activity.getSystemService(SmsManager::class.java)
        } else {
            @Suppress("DEPRECATION")
            SmsManager.getDefault()
        }
        var sent = 0
        val errors = mutableListOf<String>()
        for (n in numbers.map { it.trim() }.filter { it.isNotEmpty() }) {
            try {
                val parts = sms.divideMessage(text)
                sms.sendMultipartTextMessage(n, null, parts, null, null)
                sent++
            } catch (e: Exception) {
                errors.add("$n : ${e.message}")
            }
        }
        result.success(mapOf("sent" to sent, "errors" to errors))
    }

    // ---- locking the screen ------------------------------------------------------

    private fun policy() = activity.getSystemService(Context.DEVICE_POLICY_SERVICE) as DevicePolicyManager
    private fun admin() = ComponentName(activity, SosAdminReceiver::class.java)

    private fun allowLock(result: MethodChannel.Result) {
        if (policy().isAdminActive(admin())) {
            result.success(true)
            return
        }
        pendingAdmin?.success(false)
        pendingAdmin = result
        val intent = Intent(DevicePolicyManager.ACTION_ADD_DEVICE_ADMIN)
            .putExtra(DevicePolicyManager.EXTRA_DEVICE_ADMIN, admin())
            .putExtra(
                DevicePolicyManager.EXTRA_ADD_EXPLANATION,
                "UpChat verrouille l’écran 10 secondes après un SOS, pour que personne ne puisse annuler l’alerte à ta place. C’est le seul droit demandé.",
            )
        try {
            activity.startActivityForResult(intent, ALLOW_LOCK)
        } catch (_: ActivityNotFoundException) {
            pendingAdmin = null
            result.success(false)
        }
    }

    private fun lockNow(): Boolean = try {
        if (policy().isAdminActive(admin())) {
            policy().lockNow()
            true
        } else false
    } catch (_: SecurityException) {
        false
    }

    // ---- inviting: the app's own APK, sent by Bluetooth, Quick Share… ------------

    private fun shareApp(text: String): Boolean {
        return try {
            val dir = File(activity.cacheDir, "share").apply { mkdirs() }
            val apk = File(dir, "UpChat.apk")
            File(activity.applicationInfo.sourceDir).copyTo(apk, overwrite = true)
            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.updates", apk)
            val send = Intent(Intent.ACTION_SEND)
                .setType("application/vnd.android.package-archive")
                .putExtra(Intent.EXTRA_STREAM, uri)
                .putExtra(Intent.EXTRA_TEXT, text)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            activity.startActivity(Intent.createChooser(send, "Partager UpChat").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION))
            true
        } catch (_: Exception) {
            false
        }
    }

    companion object {
        const val PICK_CONTACT = 7301
        const val ALLOW_LOCK = 7302
    }
}
