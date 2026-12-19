package com.upchat.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel

/**
 * Keeps UpChat running while it talks with the phones around and the app is
 * closed, so messages keep arriving (and are relayed for others) and
 * notifications keep showing. Android requires a visible notification for
 * this; it lets the user switch UpChat off.
 */
class MeshService : Service() {
    companion object {
        private const val CHANNEL = "mesh_active"
        private const val NOTIFICATION = 4242
        private const val ACTION_DISCONNECT = "com.upchat.app.DISCONNECT"

        @Volatile
        var running: MeshService? = null
            private set

        fun show(context: Context, title: String, text: String) {
            val service = running
            if (service != null) {
                service.update(title, text)
                return
            }
            val intent = Intent(context, MeshService::class.java)
                .putExtra("title", title)
                .putExtra("text", text)
            // Throws when Android does not let the app start it from the background.
            context.startForegroundService(intent)
        }

        fun hide(context: Context) {
            context.stopService(Intent(context, MeshService::class.java))
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_DISCONNECT) {
            // Ask the app to switch off; it then stops this service.
            FlutterEngineCache.getInstance().get(UpChatEngine.ID)?.let {
                MethodChannel(it.dartExecutor.binaryMessenger, "upchat/background").invokeMethod("disconnect", null)
            } ?: stopSelf()
            return START_NOT_STICKY
        }
        val title = intent?.getStringExtra("title") ?: "UpChat"
        val text = intent?.getStringExtra("text") ?: ""
        createChannel()
        val type = if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE else 0
        ServiceCompat.startForeground(this, NOTIFICATION, build(title, text), type)
        running = this
        // Without its app the service has nothing to keep alive: no restart.
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        if (running === this) running = null
        super.onDestroy()
    }

    fun update(title: String, text: String) {
        getSystemService(NotificationManager::class.java)?.notify(NOTIFICATION, build(title, text))
    }

    private fun createChannel() {
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL) != null) return
        val channel = NotificationChannel(CHANNEL, "UpChat actif", NotificationManager.IMPORTANCE_LOW).apply {
            description = "Indique qu’UpChat reste joignable par les téléphones proches quand l’application est fermée."
            setShowBadge(false)
        }
        manager.createNotificationChannel(channel)
    }

    private fun build(title: String, text: String): Notification {
        val open = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val disconnect = PendingIntent.getService(
            this, 1,
            Intent(this, MeshService::class.java).setAction(ACTION_DISCONNECT),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        return NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(R.drawable.ic_stat_upchat)
            .setContentTitle(title)
            .setContentText(text)
            .setContentIntent(open)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .addAction(0, "Désactiver", disconnect)
            .build()
    }
}
