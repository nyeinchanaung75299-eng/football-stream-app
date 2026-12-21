package com.example.football_viewer

import android.Manifest
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var viewerNotifications: ViewerSystemNotifications? = null
    private val channelName = "football_stream/native_player"

    companion object {
        private var playerEventChannel: MethodChannel? = null

        fun emitPlayerEvent(
            event: String,
            properties: Map<String, Any?> = emptyMap()
        ) {
            playerEventChannel?.invokeMethod(
                "playerEvent",
                mapOf(
                    "event" to event,
                    "properties" to properties
                )
            )
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        viewerNotifications?.onNewIntent(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        viewerNotifications = ViewerSystemNotifications(
            this, flutterEngine.dartExecutor.binaryMessenger
        )

        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            channelName
        )
        playerEventChannel = channel

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "football_stream/reminders")
            .setMethodCallHandler { call, result ->
                if (call.method == "cancel") {
                    // V33: cancel the kickoff alarm for this match id.
                    val cancelId = call.argument<String>("id").orEmpty()
                    val cancelIntent = Intent(this, KickoffReminderReceiver::class.java).apply {
                        data = Uri.Builder().scheme("nca-reminder").authority("match").appendPath(cancelId).build()
                    }
                    val pending = PendingIntent.getBroadcast(this, 0, cancelIntent,
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                    getSystemService(AlarmManager::class.java).cancel(pending)
                    pending.cancel()
                    getSharedPreferences("kickoff_reminders", Context.MODE_PRIVATE)
                        .edit().remove(cancelId).apply()
                    result.success("cancelled")
                    return@setMethodCallHandler
                }
                if (call.method != "schedule") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (Build.VERSION.SDK_INT >= 33 &&
                    checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                ) {
                    requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 427)
                    result.success("permission")
                    return@setMethodCallHandler
                }
                val notifications = getSystemService(NotificationManager::class.java)
                if (!notifications.areNotificationsEnabled()) {
                    result.success("disabled")
                    return@setMethodCallHandler
                }

                val id = call.argument<String>("id").orEmpty()
                val title = call.argument<String>("title").orEmpty().take(120)
                val language = call.argument<String>("language").orEmpty()
                val kickoff = call.argument<Number>("kickoff")?.toLong() ?: 0L
                val now = System.currentTimeMillis()
                if (id.isBlank() || kickoff <= now || kickoff - now > 90L * 24 * 60 * 60 * 1000) {
                    result.success("invalid")
                    return@setMethodCallHandler
                }
                val alarm = Intent(this, KickoffReminderReceiver::class.java).apply {
                    data = Uri.Builder().scheme("nca-reminder").authority("match").appendPath(id).build()
                    putExtra("title", title)
                    putExtra("kickoff", kickoff)
                    putExtra("matchId", id)
                    putExtra("language", language)
                }
                // V3-18: persist for boot reschedule.
                getSharedPreferences("kickoff_reminders", Context.MODE_PRIVATE)
                    .edit()
                    .putString(id, "$kickoff\n$language\n$title")
                    .apply()
                val pending = PendingIntent.getBroadcast(this, 0, alarm,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
                getSystemService(AlarmManager::class.java).setAndAllowWhileIdle(
                    AlarmManager.RTC_WAKEUP, maxOf(now, kickoff - 10 * 60 * 1000), pending)
                result.success("scheduled")
            }

        // S3: offline/metered state so Dart can throttle background polls
        // on mobile data. ACCESS_NETWORK_STATE is already declared.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,
            "football_stream/connectivity")
            .setMethodCallHandler { call, result ->
                if (call.method != "getState") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                try {
                    val manager = getSystemService(ConnectivityManager::class.java)
                    val network = manager?.activeNetwork
                    val capabilities = network?.let {
                        manager.getNetworkCapabilities(it)
                    }
                    val offline = capabilities == null ||
                        !capabilities.hasCapability(
                            NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    val metered = !offline && !capabilities!!.hasCapability(
                        NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
                    result.success(mapOf("offline" to offline,
                        "metered" to metered))
                } catch (_: Exception) {
                    result.success(mapOf("offline" to false,
                        "metered" to false))
                }
            }

        channel.setMethodCallHandler { call, result ->
            if (call.method == "updatePlayerSources") {
                val sessionId = call.argument<String>("sessionId").orEmpty()
                val sourcesJson = call.argument<String>("sourcesFile")
                    ?.let { path ->
                        runCatching { java.io.File(path).readText() }.getOrNull()
                    }
                    ?: call.argument<String>("sourcesJson").orEmpty()
                result.success(NativePlayerActivity.appendSources(sessionId, sourcesJson))
                return@setMethodCallHandler
            }
            if (call.method != "openPlayer") {
                result.notImplemented()
                return@setMethodCallHandler
            }

            val sourcesFile = call.argument<String>("sourcesFile").orEmpty()
            if (sourcesFile.isBlank() &&
                call.argument<String>("sourcesJson").isNullOrBlank()) {
                result.error("EMPTY_SOURCES", "No player sources.", null)
                return@setMethodCallHandler
            }

            val sessionId = call.argument<String>("sessionId").orEmpty()
            NativePlayerActivity.prepareOpeningSession(sessionId)
            try {
                startActivity(Intent(this, NativePlayerActivity::class.java).apply {
                    putExtra("sourcesFile", sourcesFile)
                    putExtra("language",
                        call.argument<String>("language").orEmpty())
                    putExtra(
                        "selectedIndex",
                        call.argument<Int>("selectedIndex") ?: 0
                    )
                    putExtra("title", call.argument<String>("title").orEmpty())
                    putExtra("matchId", call.argument<String>("matchId").orEmpty())
                    putExtra("sessionId", sessionId)
                    putExtra("watchTappedAtMs", call.argument<Number>("watchTappedAtMs")?.toLong() ?: 0L)
                    putExtra("startPositionSeconds", call.argument<Number>("startPositionSeconds")?.toInt() ?: 0)
                    putExtra("scoreLabel", call.argument<String>("scoreLabel").orEmpty())
                    putExtra("sleepTimerMinutes", call.argument<Number>("sleepTimerMinutes")?.toInt() ?: 0)
                    putExtra("backgroundPlay", call.argument<Boolean>("backgroundPlay") ?: false)
                    putExtra("statsForNerds", call.argument<Boolean>("statsForNerds") ?: false)
                    putExtra("dataSaver", call.argument<Boolean>("dataSaver") ?: false)
                })
            } catch (_: Exception) {
                NativePlayerActivity.cancelOpeningSession(sessionId)
                result.error("PLAYER_OPEN_FAILED", "Could not open player.", null)
                return@setMethodCallHandler
            }

            result.success(null)
        }
    }
}

class KickoffReminderReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val kickoff = intent.getLongExtra("kickoff", 0L)
        // Doze may deliver late; still show within 30 min of kickoff
        // (as "started") instead of silently dropping the reminder.
        val lateMs = System.currentTimeMillis() - kickoff
        if (lateMs > 30 * 60 * 1000) return
        val notifications = context.getSystemService(NotificationManager::class.java)
        val channel = "kickoff_reminders"
        if (Build.VERSION.SDK_INT >= 26) {
            notifications.createNotificationChannel(
                NotificationChannel(channel, "Kickoff reminders", NotificationManager.IMPORTANCE_DEFAULT))
        }
        val matchId = intent.getStringExtra("matchId").orEmpty()
        val openIntent = Intent(context, MainActivity::class.java).apply {
            if (matchId.isNotBlank()) {
                data = Uri.Builder().scheme("nca").authority("match")
                    .appendPath(matchId).build()
                putExtra("matchId", matchId)
            }
        }
        val open = PendingIntent.getActivity(context, matchId.hashCode(), openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        @Suppress("DEPRECATION")
        val notification = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(context, channel)
            else Notification.Builder(context)
        notifications.notify(intent.dataString, 0, notification
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(intent.getStringExtra("title") ?: "Match kickoff")
            .setContentText(
                if (intent.getStringExtra("language") == "my")
                    if (lateMs >= 0) "ပွဲစပြီ။" else "ပွဲစတော့မည်။"
                else if (lateMs >= 0) "The match has started."
                else "Kickoff is coming up.")
            .setContentIntent(open)
            .setAutoCancel(true)
            .build())
    }
}


/** V3-18: reschedule kickoff reminders after reboot. */
class KickoffBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED) return
        val prefs = context.getSharedPreferences(
            "kickoff_reminders", Context.MODE_PRIVATE)
        val alarmManager = context.getSystemService(AlarmManager::class.java)
        val now = System.currentTimeMillis()
        for ((id, raw) in prefs.all) {
            val parts = (raw as? String)?.split("\n", limit = 3) ?: continue
            val kickoff = parts.getOrNull(0)?.toLongOrNull() ?: continue
            if (kickoff <= now) {
                prefs.edit().remove(id).apply()
                continue
            }
            val alarm = Intent(context, KickoffReminderReceiver::class.java).apply {
                data = Uri.Builder().scheme("nca-reminder").authority("match")
                    .appendPath(id).build()
                putExtra("title", parts.getOrNull(2).orEmpty())
                putExtra("kickoff", kickoff)
                putExtra("matchId", id)
                putExtra("language", parts.getOrNull(1).orEmpty())
            }
            val pending = PendingIntent.getBroadcast(context, 0, alarm,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            alarmManager.setAndAllowWhileIdle(
                AlarmManager.RTC_WAKEUP,
                maxOf(now, kickoff - 10 * 60 * 1000), pending)
        }
    }
}
