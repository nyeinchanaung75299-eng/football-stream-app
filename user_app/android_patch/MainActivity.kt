package com.example.football_viewer

import android.Manifest
import android.app.Activity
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
import android.speech.RecognizerIntent
import android.os.Build
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.util.Calendar

class MainActivity : FlutterActivity() {
    private var viewerNotifications: ViewerSystemNotifications? = null
    private var pendingMatchId: String? = null
    private var homeWidgetChannel: MethodChannel? = null
    private var voiceResult: MethodChannel.Result? = null
    private val channelName = "football_stream/native_player"

    companion object {
        private var playerEventChannel: MethodChannel? = null
        const val VOICE_REQUEST = 913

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

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        captureMatchIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        captureMatchIntent(intent)
        viewerNotifications?.onNewIntent(intent)
    }

    // Home-widget / kickoff-reminder taps carry a matchId extra; forward
    // it to Dart (HomeWidgetBridge.pendingMatchId) so the match is
    // pinned instead of landing on a generic Live list.
    private fun captureMatchIntent(intent: Intent?) {
        val id = intent?.getStringExtra("matchId")?.trim().orEmpty()
        if (id.isEmpty()) return
        pendingMatchId = id
        homeWidgetChannel?.invokeMethod("openMatch", id)
    }

    @Deprecated("Deprecated in Android SDK")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != VOICE_REQUEST) return
        val result = voiceResult
        voiceResult = null
        // All hypotheses, best first: the correct team/channel name is
        // often not the recognizer's top guess, and Dart fuzzy-matches
        // the alternatives against loaded names.
        val heard = if (resultCode == Activity.RESULT_OK) {
            data?.getStringArrayListExtra(RecognizerIntent.EXTRA_RESULTS)
                ?.map { it.trim() }?.filter { it.isNotEmpty() }
                .orEmpty()
        } else emptyList()
        result?.success(heard.ifEmpty { null })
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

        // Voice search: system RecognizerIntent UI owns the microphone
        // permission, so the app needs no RECORD_AUDIO permission and
        // no speech plugin. Devices without a recognizer (or without a
        // my-MM language pack) report unavailable and Dart says so.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger,
            "football_stream/voice_search")
            .setMethodCallHandler { call, result ->
                if (call.method != "recognize") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                if (voiceResult != null) {
                    result.success(null)
                    return@setMethodCallHandler
                }
                val localeTag = call.argument<String>("locale").orEmpty()
                val recognizer = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL,
                        RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                    putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 5)
                    if (localeTag.isNotBlank()) {
                        putExtra(RecognizerIntent.EXTRA_LANGUAGE, localeTag)
                        putExtra(RecognizerIntent.EXTRA_LANGUAGE_PREFERENCE, localeTag)
                    }
                    putExtra(RecognizerIntent.EXTRA_PROMPT,
                        if (localeTag.startsWith("my")) "အသင်းအမည် ပြောပါ"
                        else "Say a team or channel name")
                }
                if (recognizer.resolveActivity(packageManager) == null) {
                    result.error("VOICE_UNAVAILABLE",
                        "No speech recognizer on this device.", null)
                    return@setMethodCallHandler
                }
                voiceResult = result
                try {
                    @Suppress("DEPRECATION")
                    startActivityForResult(recognizer, VOICE_REQUEST)
                } catch (_: Exception) {
                    voiceResult = null
                    result.error("VOICE_UNAVAILABLE",
                        "Could not start voice search.", null)
                }
            }

        // Home-screen widget: Dart pushes already-loaded match text;
        // native only persists + re-renders. No network from the widget.
        val widgetChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "football_stream/home_widget"
        )
        homeWidgetChannel = widgetChannel
        widgetChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "update" -> {
                    getSharedPreferences(MatchWidgetProvider.PREFS,
                        Context.MODE_PRIVATE).edit()
                        .putString("title",
                            call.argument<String>("title").orEmpty().take(80))
                        .putString("subtitle",
                            call.argument<String>("subtitle").orEmpty().take(80))
                        .putString("matchId",
                            call.argument<String>("matchId").orEmpty().take(80))
                        .apply()
                    MatchWidgetProvider.refreshAll(this)
                    result.success(null)
                }
                "pendingMatchId" -> {
                    val id = pendingMatchId
                    pendingMatchId = null
                    result.success(id)
                }
                else -> result.notImplemented()
            }
        }
        pendingMatchId?.let { widgetChannel.invokeMethod("openMatch", it) }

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
                    putExtra("quietHours", call.argument<Boolean>("quietHours") ?: false)
                    putExtra("quietStartHour", call.argument<Number>("quietStartHour")?.toInt() ?: 23)
                    putExtra("quietEndHour", call.argument<Number>("quietEndHour")?.toInt() ?: 7)
                }
                // V-3: JSON persistence (title may contain newlines).
                val stored = JSONObject()
                    .put("kickoff", kickoff)
                    .put("language", language)
                    .put("title", title)
                    .put("quietHours", call.argument<Boolean>("quietHours") ?: false)
                    .put("quietStartHour", call.argument<Number>("quietStartHour")?.toInt() ?: 23)
                    .put("quietEndHour", call.argument<Number>("quietEndHour")?.toInt() ?: 7)
                getSharedPreferences("kickoff_reminders", Context.MODE_PRIVATE)
                    .edit()
                    .putString(id, stored.toString())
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
        val matchIdEarly = intent.getStringExtra("matchId").orEmpty()
        // V-3: fired reminder is removed so reboot cannot re-send it.
        if (matchIdEarly.isNotBlank()) {
            context.getSharedPreferences("kickoff_reminders", Context.MODE_PRIVATE)
                .edit().remove(matchIdEarly).apply()
        }
        // V-20: quiet hours also cover kickoff reminders.
        if (intent.getBooleanExtra("quietHours", false)) {
            val hour = Calendar.getInstance().get(Calendar.HOUR_OF_DAY)
            val start = intent.getIntExtra("quietStartHour", 23)
            val end = intent.getIntExtra("quietEndHour", 7)
            val quiet = if (start == end) false
                else if (start < end) hour in start until end
                else hour >= start || hour < end
            if (quiet) return
        }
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
            val text = raw as? String ?: continue
            // V-3: JSON format; legacy newline format still readable.
            val json = runCatching { JSONObject(text) }.getOrNull()
            val parts = if (json == null) text.split("\n", limit = 3) else emptyList()
            val kickoff = json?.optLong("kickoff")
                ?: parts.getOrNull(0)?.toLongOrNull() ?: continue
            if (kickoff <= now) {
                prefs.edit().remove(id).apply()
                continue
            }
            val alarm = Intent(context, KickoffReminderReceiver::class.java).apply {
                data = Uri.Builder().scheme("nca-reminder").authority("match")
                    .appendPath(id).build()
                putExtra("title", json?.optString("title") ?: parts.getOrNull(2).orEmpty())
                putExtra("kickoff", kickoff)
                putExtra("matchId", id)
                putExtra("language", json?.optString("language") ?: parts.getOrNull(1).orEmpty())
                putExtra("quietHours", json?.optBoolean("quietHours") ?: false)
                putExtra("quietStartHour", json?.optInt("quietStartHour", 23) ?: 23)
                putExtra("quietEndHour", json?.optInt("quietEndHour", 7) ?: 7)
            }
            val pending = PendingIntent.getBroadcast(context, 0, alarm,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            alarmManager.setAndAllowWhileIdle(
                AlarmManager.RTC_WAKEUP,
                maxOf(now, kickoff - 10 * 60 * 1000), pending)
        }
    }
}
