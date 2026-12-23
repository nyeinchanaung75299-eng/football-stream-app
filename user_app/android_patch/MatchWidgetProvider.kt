package com.example.football_viewer

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.widget.RemoteViews

/**
 * Home-screen widget: earliest live match, else next kickoff.
 *
 * Data comes only from what the app already loaded (Dart pushes it via
 * the football_stream/home_widget channel into SharedPreferences).
 * The widget itself never touches the network, so it adds no Vercel,
 * Cloudflare KV or polling cost. updatePeriodMillis is 0 in the widget
 * info: refresh happens when the app loads matches, not on a timer.
 */
class MatchWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(
        context: Context,
        manager: AppWidgetManager,
        ids: IntArray
    ) {
        for (id in ids) render(context, manager, id)
    }

    companion object {
        const val PREFS = "nca_home_widget"

        fun refreshAll(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(
                ComponentName(context, MatchWidgetProvider::class.java)
            )
            for (id in ids) render(context, manager, id)
        }

        private fun render(context: Context, manager: AppWidgetManager, id: Int) {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val title = prefs.getString("title", null)
                ?.takeIf { it.isNotBlank() } ?: "NCA Football"
            val subtitle = prefs.getString("subtitle", null)
                ?.takeIf { it.isNotBlank() } ?: "Tap to open live matches"
            val matchId = prefs.getString("matchId", "").orEmpty()
            val views = RemoteViews(context.packageName, R.layout.nca_match_widget)
            views.setTextViewText(R.id.nca_widget_title, title)
            views.setTextViewText(R.id.nca_widget_subtitle, subtitle)
            val open = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP
                if (matchId.isNotBlank()) {
                    data = Uri.Builder().scheme("nca").authority("match")
                        .appendPath(matchId).build()
                    putExtra("matchId", matchId)
                }
            }
            val pending = PendingIntent.getActivity(
                context, id, open,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
            views.setOnClickPendingIntent(R.id.nca_widget_root, pending)
            manager.updateAppWidget(id, views)
        }
    }
}
