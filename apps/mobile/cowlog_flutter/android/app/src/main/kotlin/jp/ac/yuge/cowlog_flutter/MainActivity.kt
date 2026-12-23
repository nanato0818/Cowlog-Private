package jp.ac.yuge.cowlog_flutter

import android.app.*
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import com.google.firebase.messaging.FirebaseMessaging
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

private const val ALERTS = "cowlog_alerts"
private const val REQUEST = 4721
private fun Context.alerts(): NotificationManager {
    val manager = getSystemService(NotificationManager::class.java)
    if (Build.VERSION.SDK_INT >= 26) {
        manager.createNotificationChannel(NotificationChannel(ALERTS, "牧場からの通知", NotificationManager.IMPORTANCE_DEFAULT))
    }
    return manager
}

class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pending: MethodChannel.Result? = null
    private var opened: Map<String, String>? = null

    private fun capture(source: Intent?) {
        val id = source?.getStringExtra("event_id") ?: return
        opened = mapOf("event_id" to id, "cow_id" to source.getStringExtra("cow_id").orEmpty())
        source.removeExtra("event_id")
        channel?.invokeMethod("opened", null)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        capture(intent)
    }

    private fun status(): Int {
        val manager = alerts()
        if (manager.areNotificationsEnabled() && (Build.VERSION.SDK_INT < 26 ||
            manager.getNotificationChannel(ALERTS)?.importance != NotificationManager.IMPORTANCE_NONE)) return 2
        return if (Build.VERSION.SDK_INT >= 33 && !getPreferences(MODE_PRIVATE).getBoolean("asked", false)) 0 else 1
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        capture(intent)
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, "cowlog/push").also {
            it.setMethodCallHandler { call, result ->
                when (call.method) {
                    "status" -> result.success(status())
                    "environment" -> result.success("android")
                    "takeOpened" -> { result.success(opened); opened = null }
                    "authorize" -> if (Build.VERSION.SDK_INT >= 33 && status() == 0 && pending == null) {
                        pending = result
                        getPreferences(MODE_PRIVATE).edit().putBoolean("asked", true).apply()
                        requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), REQUEST)
                    } else result.success(status() == 2)
                    "unregister" -> {
                        opened = null
                        alerts().cancelAll()
                        FirebaseMessaging.getInstance().deleteToken().addOnCompleteListener {
                            if (!isDestroyed) result.success(null)
                        }
                    }
                    "register" -> FirebaseMessaging.getInstance().token.addOnCompleteListener { task ->
                        if (!isDestroyed) result.success(if (task.isSuccessful) task.result else null)
                    }
                    "settings" -> {
                        val page = if (Build.VERSION.SDK_INT >= 26)
                            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                        else Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName"))
                        runCatching { startActivity(page) }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        if (code == REQUEST) { pending?.success(status() == 2); pending = null }
    }
}

class CowlogMessaging : FirebaseMessagingService() {
    override fun onMessageReceived(message: RemoteMessage) {
        val notice = message.notification ?: return
        val id = message.data["event_id"] ?: return
        val manager = alerts()
        if (!manager.areNotificationsEnabled()) return
        val tap = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("event_id", id)
            putExtra("cow_id", message.data["cow_id"].orEmpty())
        }
        val action = PendingIntent.getActivity(this, id.hashCode(), tap, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        @Suppress("DEPRECATION")
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, ALERTS) else Notification.Builder(this)
        val notification = builder.setSmallIcon(R.drawable.ic_alert).setContentTitle(notice.title)
            .setContentText(notice.body).setStyle(Notification.BigTextStyle().bigText(notice.body))
            .setContentIntent(action).setAutoCancel(true).build()
        try { manager.notify(id, 1, notification) } catch (_: SecurityException) { /* Permission revoked. */ }
    }
}
