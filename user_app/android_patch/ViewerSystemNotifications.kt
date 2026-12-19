package com.example.football_viewer

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.drawable.Icon
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal class ViewerSystemNotifications(
    private val activity: MainActivity,
    messenger: BinaryMessenger
) {
    private val channel = MethodChannel(messenger, "football_stream/viewer_notifications")
    private val manager = activity.getSystemService(NotificationManager::class.java)

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "initialize" -> {
                    createChannel()
                    result.success(null)
                }
                "consumeTap" -> result.success(consumeTap())
                "openNotificationSettings" -> {
                    // Viewer-34 recovery path after permission denial.
                    try {
                        val intent = if (Build.VERSION.SDK_INT >= 26) {
                            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                .putExtra(Settings.EXTRA_APP_PACKAGE, activity.packageName)
                        } else {
                            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                                .setData(Uri.parse("package:" + activity.packageName))
                        }
                        activity.startActivity(intent)
                    } catch (_: Exception) {
                    }
                    result.success(null)
                }
                "show" -> {
                    show(call)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun onNewIntent(intent: Intent) {
        if (intent.action == OPEN_ANNOUNCEMENT) {
            activity.intent = intent
            channel.invokeMethod("opened", null)
        }
    }

    private fun consumeTap(): Map<String, String?>? {
        val intent = activity.intent ?: return null
        if (intent.action != OPEN_ANNOUNCEMENT) return null
        intent.action = null
        return mapOf(
            "destination" to intent.getStringExtra("destination"),
            "campaign_id" to intent.getStringExtra("campaign_id")
        )
    }

    private fun createChannel() {
        if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(
                ANNOUNCEMENTS, "NCA announcements", NotificationManager.IMPORTANCE_HIGH
            ))
        }
    }

    @Suppress("DEPRECATION")
    private fun show(call: MethodCall) {
        if (!manager.areNotificationsEnabled()) return
        val id = call.argument<String>("id") ?: return
        val open = Intent(activity, MainActivity::class.java).apply {
            action = OPEN_ANNOUNCEMENT
            data = Uri.Builder().scheme("nca-notification").authority("announcement")
                .appendPath(id).build()
            flags = Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra("destination", call.argument<String>("destination"))
            putExtra("campaign_id", call.argument<String>("campaign_id"))
        }
        val pending = PendingIntent.getActivity(activity, 0, open,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val body = call.argument<String>("body").orEmpty()
        val image = decodeImage(call.argument<ByteArray>("image"))
        val notification = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(activity, ANNOUNCEMENTS)
            else Notification.Builder(activity)
                .setPriority(Notification.PRIORITY_HIGH)
                .setDefaults(Notification.DEFAULT_ALL)
        notification
            .setSmallIcon(R.drawable.nca_icon)
            .setLargeIcon(Icon.createWithResource(activity, R.drawable.nca_icon))
            .setContentTitle(call.argument<String>("title") ?: "NCA")
            .setContentText(body)
            .setContentIntent(pending)
            .setAutoCancel(true)
        if (image != null) {
            notification.setStyle(Notification.BigPictureStyle().bigPicture(image).setSummaryText(body))
        } else {
            notification.setStyle(Notification.BigTextStyle().bigText(body))
        }
        try {
            manager.notify(id, 0, notification.build())
        } catch (_: SecurityException) {
            // Permission may change between checking and posting.
        }
    }

    private fun decodeImage(bytes: ByteArray?): Bitmap? {
        if (bytes == null || bytes.size > 1024 * 1024) return null
        val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
        if (options.outWidth <= 0 || options.outHeight <= 0) return null
        var sample = 1
        while (maxOf(options.outWidth, options.outHeight) / sample > 512) sample *= 2
        options.inSampleSize = sample
        options.inJustDecodeBounds = false
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
    }

    private companion object {
        const val ANNOUNCEMENTS = "nca_viewer_announcements"
        const val OPEN_ANNOUNCEMENT = "com.example.football_viewer.OPEN_ANNOUNCEMENT"
    }
}
