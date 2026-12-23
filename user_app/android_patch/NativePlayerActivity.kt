package com.example.football_viewer

import android.app.Activity
import android.app.AlertDialog
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.PictureInPictureParams
import android.app.RemoteAction
import android.app.Service
import android.content.pm.ServiceInfo
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.IBinder
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.drawable.Icon
import android.util.Rational
import android.content.pm.ActivityInfo
import android.content.res.Configuration
import android.graphics.Color
import android.content.res.ColorStateList
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.LayerDrawable
import android.graphics.drawable.ClipDrawable
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.text.TextUtils
import android.util.Base64
import android.view.GestureDetector
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.ArrayAdapter
import android.widget.FrameLayout
import android.widget.HorizontalScrollView
import android.widget.LinearLayout
import android.widget.PopupMenu
import android.widget.SeekBar
import android.widget.ScrollView
import android.widget.TextView
import androidx.media3.common.C
import androidx.media3.common.AudioAttributes
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.Timeline
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.Tracks
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.drm.DefaultDrmSessionManager
import androidx.media3.exoplayer.drm.FrameworkMediaDrm
import androidx.media3.exoplayer.drm.HttpMediaDrmCallback
import androidx.media3.exoplayer.drm.LocalMediaDrmCallback
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import androidx.media3.exoplayer.upstream.DefaultBandwidthMeter
import androidx.media3.ui.AspectRatioFrameLayout
import androidx.media3.ui.PlayerView
import org.json.JSONArray
import java.net.URI
import java.lang.ref.WeakReference
import java.util.Locale

// Uses elapsed time only while playback is expected. Seeking, pausing and
// backgrounding reset the progress baseline rather than consuming a deadline.
internal class PlaybackProgressWatchdog(
    private val startupTimeoutMs: Long = 20000L,
    private val progressTimeoutMs: Long = 25000L
) {
    var started = false
        private set
    private var lastProgressAt = 0L
    private var lastPosition = 0L
    private var initialized = false

    fun resetBaseline(now: Long, position: Long) {
        initialized = true
        lastProgressAt = now
        lastPosition = position
    }

    fun rendered(now: Long, position: Long) {
        started = true
        resetBaseline(now, position)
    }

    fun stalledForMs(now: Long): Long = (now - lastProgressAt).coerceAtLeast(0L)

    // Positive position changes are progress only after discontinuity listeners
    // have reset the baseline; a seek itself must never count as a first frame.
    fun sample(now: Long, position: Long, active: Boolean): Boolean {
        if (!initialized || !active) {
            resetBaseline(now, position)
            return false
        }
        if (position > lastPosition) {
            started = true
            lastProgressAt = now
        } else if (position < lastPosition) {
            lastProgressAt = now
        }
        lastPosition = position
        val timeout = if (started) progressTimeoutMs else startupTimeoutMs
        return now - lastProgressAt >= timeout
    }
}

@UnstableApi
class NativePlayerActivity : Activity() {
    companion object {
        private var activePlayer = WeakReference<NativePlayerActivity>(null)
        private val sourceSessions = PlaybackSourceSessions()

        // V-33: notification/MediaSession pause reaches the live player.
        fun pauseFromBackgroundNotification() {
            val activity = activePlayer.get() ?: return
            activity.runOnUiThread {
                activity.player?.pause()
                activity.stopBackgroundPlayback()
            }
        }

        fun prepareOpeningSession(sessionId: String) {
            sourceSessions.begin(sessionId)
        }

        fun cancelOpeningSession(sessionId: String) {
            sourceSessions.close(sessionId)
        }

        fun appendSources(sessionId: String, json: String): Boolean {
            if (sessionId.isBlank() || json.isBlank() || !sourceSessions.isCurrent(sessionId)) return false
            val activity = activePlayer.get()
            if (activity == null || sessionId != activity.sessionId ||
                activity.isFinishing || activity.isDestroyed) {
                return sourceSessions.enqueueIfOpening(sessionId, json)
            }
            activity.runOnUiThread {
                if (activePlayer.get() === activity && sessionId == activity.sessionId &&
                    sourceSessions.isCurrent(sessionId) && !activity.isFinishing && !activity.isDestroyed) {
                    activity.appendSessionSources(json)
                }
            }
            return true
        }
    }

    private var player: ExoPlayer? = null
    private var trackSelector: DefaultTrackSelector? = null
    private lateinit var playerView: PlayerView
    private lateinit var videoHost: FrameLayout
    private lateinit var topBar: LinearLayout
    private var controlsVisible = true
    private var controlsHideRunnable: Runnable? = null
    private val controlsHideDelayMs = 7000L
    private lateinit var settingsButton: TextView
    private lateinit var serverRail: LinearLayout
    private lateinit var serverRailScroll: HorizontalScrollView
    private lateinit var statusText: TextView
    private lateinit var compactControls: LinearLayout
    private lateinit var compactPlay: TextView
    private lateinit var compactTime: TextView
    private lateinit var compactSeek: SeekBar
    private lateinit var displayModeButton: TextView
    private lateinit var terminalActions: LinearLayout
    private lateinit var rewindButton: TextView
    private lateinit var forwardButton: TextView
    private lateinit var liveButton: TextView
    private var pausedForBackground = false
    private var pipReceiver: BroadcastReceiver? = null
    private var forcedQualityHeight: Int? = null
    private lateinit var settingsPanel: LinearLayout
    private lateinit var settingsScroll: ScrollView
    private lateinit var settingsItems: LinearLayout
    private var settingsSection = "video"
    private var selectedAudioLabel: String? = null
    private var selectedSubtitleLabel: String? = null
    private var displayMode = 0 // 0=Fit, 1=Full, 2=Zoom
    // Data-saver preference from Dart (was sent but never forwarded/read,
    // so the cap below never applied on Android).
    private var dataSaver = false
    private var restoredIndex: Int? = null
    private var pendingRestorePositionMs: Long = 0L
    private var lastLayoutKey: String = ""
    private val topBarGradient by lazy {
        GradientDrawable(
            GradientDrawable.Orientation.TOP_BOTTOM,
            intArrayOf(Color.argb(218, 0, 0, 0), Color.argb(105, 0, 0, 0))
        )
    }
    private var displayCutoutSafeRight = 0 // Control inset only, never video.

    private var sources = JSONArray()
    private val routeOverrides = mutableMapOf<Int, String>()
    // Backend-3: license URL paired with a route-fallback stream URL,
    // so the ClearKey request follows the route that is playing.
    private val routeLicenseOverrides = mutableMapOf<Int, String>()
    private var selectedServerIndex = 0
    private val bandwidthMeter by lazy {
        DefaultBandwidthMeter.Builder(applicationContext)
            .setInitialBitrateEstimate(if (dataSaver) 400000L else 1000000L)
            .build()
    }
    private var matchId = ""
    private var watchTappedAtMs = 0L
    private var firstFrameReported = false
    private var sessionId = ""
    private var qualityOptions = mutableListOf<QualityOption>()
    private var forcedQualityLabel: String? = null
    private var autoFallbackTried = mutableSetOf<Int>()
    private var pendingFallback: Runnable? = null
    private var progressCheck: Runnable? = null
    private var playbackGeneration = 0
    private var activityResumed = false
    private var tickerRunnable: Runnable? = null
    private var progressWatchdog = PlaybackProgressWatchdog()
    private var sameLineRecoveryUsed = false
    private var openingStartedAt = 0L
    private var startedReported = false
    private var bufferingStartedAt: Long? = null
    private var bufferingPhase = "startup"
    private var suspendedAt: Long? = null
    private var controlsLocked = false
    private var audioOnly = false
    private var sleepRunnable: Runnable? = null
    private var playerListener: Player.Listener? = null
    private var activeGeneration = 0
    private val routeStage = mutableMapOf<Int, Int>()
    private var backgroundReceiver: BroadcastReceiver? = null
    private var mediaSession: MediaSession? = null

    private data class QualityOption(
        val label: String,
        val group: Tracks.Group,
        val trackIndex: Int,
        val height: Int,
        val bitrate: Int
    )

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // V36: restore line/position/quality across recreation.
        if (savedInstanceState != null) {
            restoredIndex = savedInstanceState.getInt("nca_index", -1)
                .takeIf { it >= 0 }
            pendingRestorePositionMs =
                savedInstanceState.getLong("nca_position", 0L)
            forcedQualityHeight = savedInstanceState
                .getInt("nca_quality_height", 0).takeIf { it > 0 }
        }
        registerPipReceiver()

        // The fullscreen Media3 player must be allowed to paint behind the
        // punch-hole camera. Resizing the PlayerView to Full/Zoom alone cannot
        // fill a system-reserved display-cutout strip. Do this before creating
        // the root view so Android measures the video against the full window.
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                window.attributes = window.attributes.apply {
                    layoutInDisplayCutoutMode =
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R)
                            WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS
                        else
                            WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                }
            }
        } catch (_: Throwable) {
            // An OEM that rejects the optional window layout must not stop playback.
        }

        try {
            createPlayerScreen()
        } catch (t: Throwable) {
            val detail = buildString {
                append("Player UI failed")
                append("\n")
                append(t.javaClass.simpleName)
                // V19: never surface URLs/tokens from exception text.
                val message = t.message?.trim().orEmpty()
                    .replace(Regex("https?://\\S+"), "[url]")
                    .replace(Regex("(?i)(token|key|kid)\\s*[:=]\\s*\\S+"), "$1=[redacted]")
                if (message.isNotEmpty()) {
                    append(": ")
                    append(message.take(180))
                }
            }
            showFatalError(detail)
        }
    }

    private fun emitPlaybackEvent(
        event: String,
        extra: Map<String, Any?> = emptyMap()
    ) {
        val source = sources.optJSONObject(selectedServerIndex)
        val streamType = when (source?.optString("streamType").orEmpty().lowercase(Locale.ROOT)) {
            "m3u8", "hls" -> "hls"
            "mpd", "dash" -> "dash"
            "mp4" -> "mp4"
            "flv" -> "flv"
            "auto", "" -> "auto"
            else -> "unknown"
        }
        val resolution = source?.optString("resolution").orEmpty().lowercase(Locale.ROOT)
        val healthStatus = source?.optString("healthStatus").orEmpty().lowercase(Locale.ROOT)
        val base = mutableMapOf<String, Any?>(
            "selected_index" to selectedServerIndex,
            "line_count" to sources.length(),
            "stream_type" to streamType,
            "resolution" to if (resolution.matches(Regex("^(\\d{3,4}p|auto|hd|sd|fhd|uhd|4k)$"))) resolution else "unknown",
            "health_status" to if (healthStatus in setOf("healthy", "unknown", "slow", "failed")) healthStatus else "unknown"
        )
        val viewerTab = source?.optString("viewerTab").orEmpty()
        if (viewerTab in setOf("live", "live2", "soco", "yyzb", "cola", "fawa", "channels", "hl", "combat")) {
            base["viewer_tab"] = viewerTab
        }
        if (matchId.matches(Regex("^[a-zA-Z0-9_:-]{1,128}$"))) {
            base["match_id"] = matchId
        }
        val lineId = sequenceOf("id", "lineId", "linkId")
            .map { source?.optString(it).orEmpty() }
            .firstOrNull { it.matches(Regex("^[a-zA-Z0-9_:-]{1,128}$")) }
        if (lineId != null) base["line_id"] = lineId
        // Never send protected paths, query tokens, headers or ClearKey values.
        val routeHost = try {
            URI(source?.optString("url").orEmpty())
                .takeIf { it.scheme?.lowercase(Locale.ROOT) in setOf("http", "https") }
                ?.host?.lowercase(Locale.ROOT)
        } catch (_: Exception) { null }
        if (!routeHost.isNullOrBlank()) base["route"] = when (routeHost) {
            "nca25-live-relay.vercel.app", "nca-network-backup-test.vercel.app" -> "vercel"
            "football-api.nyeinchanaung.us.ci",
            "football-api.nyeinchanaung.ccwu.cc" -> "cloudflare"
            else -> "direct"
        }
        base.putAll(extra)
        MainActivity.emitPlayerEvent(event, base)
    }

    private fun createPlayerScreen() {
        // Parse the payload before doing any ExoPlayer work.
        matchId = intent.getStringExtra("matchId").orEmpty()
        dataSaver = intent.getBooleanExtra("dataSaver", false)
        // F1#32 resume position (only when no recreation restore exists).
        if (pendingRestorePositionMs == 0L) {
            pendingRestorePositionMs =
                intent.getIntExtra("startPositionSeconds", 0).toLong() * 1000L
        }
        watchTappedAtMs = intent.getLongExtra("watchTappedAtMs", 0L)
        sessionId = intent.getStringExtra("sessionId").orEmpty()
        // V3-35: sources arrive via a session file, not an Intent extra.
        val json = intent.getStringExtra("sourcesFile")
            ?.let { path ->
                val text = runCatching { java.io.File(path).readText() }.getOrNull()
                // V-33: token-bearing temp file deleted after read.
                runCatching { java.io.File(path).delete() }
                text
            }
            ?: intent.getStringExtra("sourcesJson").orEmpty()
        if (json.isBlank()) {
            showFatalError("No stream source")
            return
        }

        sources = try {
            JSONArray(json)
        } catch (t: Throwable) {
            showFatalError("Invalid stream source")
            return
        }

        if (sources.length() == 0) {
            showFatalError("No stream source")
            return
        }
        if (sessionId.isNotBlank() && !sourceSessions.isCurrent(sessionId)) {
            finish()
            return
        }
        activePlayer = WeakReference(this)
        sourceSessions.register(sessionId)?.let { appendSessionSources(it) }

        displayMode = getSharedPreferences("nca_player", Context.MODE_PRIVATE)
            .getInt("aspect_$matchId", 0).coerceIn(0, 2)
        selectedServerIndex = (restoredIndex
            ?: intent.getIntExtra("selectedIndex", 0))
            .coerceIn(0, sources.length() - 1)

        val portraitStart = sources.optJSONObject(selectedServerIndex)?.optBoolean("portraitStart", false) == true
        // Start with the compact top-aligned portrait player; Rotate enters
        // full landscape playback. Preserve a manual turn across recreation.
        requestedOrientation = when {
            intent.getBooleanExtra("nca_landscape", false) ->
                ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
            portraitStart -> ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
            else -> ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        }

        // Put a content view on screen first. Some Android 12 / OEM builds can
        // be fragile if immersive-window calls happen before a decor view exists.
        val root = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
        }
        setContentView(root)

        try {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            window.statusBarColor = Color.BLACK
            window.navigationBarColor = Color.BLACK
        } catch (_: Throwable) {
            // Window cosmetics must never stop playback from starting.
        }

        playerView = PlayerView(this).apply {
            setBackgroundColor(Color.BLACK)
            resizeMode = when (displayMode) {
                1 -> AspectRatioFrameLayout.RESIZE_MODE_FILL
                2 -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
                else -> AspectRatioFrameLayout.RESIZE_MODE_FIT
            }
            // Native Media3 default controls are oversized and show unwanted
            // Previous / Next buttons. Use one slim, accessible transport row.
            useController = false
        }
        // The player controls and progress/time belong to the VIDEO box, not
        // the bottom of an otherwise empty portrait phone screen.
        videoHost = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        videoHost.addView(playerView,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        root.addView(videoHost, FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT,
            Gravity.TOP or Gravity.CENTER_HORIZONTAL))

        topBar = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(7), dp(2), dp(7), dp(2))
            setBackgroundColor(Color.rgb(11, 17, 20)) // premium ink-teal surface
            // Server name / quality / back button stay hidden until player
            // controls are shown by a tap.
            visibility = View.GONE
        }

        val back = overlayButton("←").apply {
            textSize = 18f
            contentDescription = "Back"
            setOnClickListener {
                emitPlaybackEvent("playback closed")
                finish()
            }
        }

        val scoreLabel = intent.getStringExtra("scoreLabel").orEmpty().trim()
        val safeTitle = intent.getStringExtra("title")
            .orEmpty()
            .trim()
            .take(120)
            .ifEmpty { "Football Live" }
        val titleText = TextView(this).apply {
            // B1#10 score overlay in the title bar when the feed has it.
            text = if (scoreLabel.isEmpty()) safeTitle else "$safeTitle  ·  $scoreLabel"
            setTextColor(Color.WHITE)
            textSize = 12f
            typeface = Typeface.create("sans-serif", Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(4), 0, dp(4), 0)
            contentDescription = "Match: $safeTitle"
        }

        displayModeButton = overlayButton("Fit").apply {
            contentDescription = "Original aspect ratio; tap for Full"
            textSize = 11f
            setPadding(dp(2), 0, dp(2), 0)
            setOnClickListener { toggleDisplayMode(); setControlsVisible(true) }
        }

        val rotateButton = overlayButton("↻").apply {
            textSize = 16f
            contentDescription = "Rotate video"
            setOnClickListener {
                val landscape = resources.configuration.orientation != Configuration.ORIENTATION_LANDSCAPE
                intent.putExtra("nca_landscape", landscape)
                requestedOrientation = if (landscape) ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
                    else ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                setControlsVisible(true)
            }
        }
        // Desired layout (owner screenshot 2026-12-19): top bar is only
        // back, title, Fit, rotate. Lines via Change-line pill, quality
        // via settings gear. (V18: dead server/quality buttons removed.)
        // Truly compact top chrome: 36dp flat buttons (no filled square
        // frame), one-line title. 48dp squares still looked big on device.
        topBar.addView(back, LinearLayout.LayoutParams(dp(36), dp(36)))
        topBar.addView(
            titleText,
            LinearLayout.LayoutParams(0, dp(36), 1f)
        )
        topBar.addView(
            displayModeButton,
            LinearLayout.LayoutParams(dp(36), dp(36))
        )
        topBar.addView(rotateButton, LinearLayout.LayoutParams(dp(36), dp(36)))

        root.addView(
            topBar,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.TOP
            )
        )

        serverRail = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(7), dp(2), dp(7), dp(2))
        }
        serverRailScroll = HorizontalScrollView(this).apply {
            isHorizontalScrollBarEnabled = false
            setBackgroundColor(Color.TRANSPARENT)
            addView(
                serverRail,
                FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT,
                    ViewGroup.LayoutParams.MATCH_PARENT
                )
            )
            visibility = View.GONE
        }
        // Rail belongs INSIDE the picture, above the transport controls:
        // hiding it cannot leave a black strip or reduce fullscreen video.
        videoHost.addView(
            serverRailScroll,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(34), Gravity.BOTTOM).apply {
                bottomMargin = dp(40)
            }
        )
        // One compact transport row. No Previous/Next server shortcuts.
        compactControls = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(4), 0, dp(4), 0)
            setBackgroundColor(Color.argb(90, 0, 0, 0))
            visibility = View.GONE
        }
        fun transportButton(label: String, description: String): TextView =
            TextView(this).apply {
                text = label
                contentDescription = description
                textSize = 11.5f
                setTextColor(Color.WHITE)
                gravity = Gravity.CENTER
                setPadding(0, 0, 0, 0)
                background = null
            }
        rewindButton = transportButton("↶5", "Back 5 seconds").apply {
            setOnClickListener { seekByMs(-5_000L) }
        }
        compactPlay = transportButton("Ⅱ", "Play or pause").apply {
            textSize = 15f
            setOnClickListener {
                val exo = player ?: return@setOnClickListener
                if (exo.isPlaying) exo.pause() else exo.play()
                updateCompactControls()
                setControlsVisible(true)
            }
        }
        forwardButton = transportButton("15↷", "Forward 15 seconds").apply {
            setOnClickListener { seekByMs(15_000L) }
        }
        liveButton = transportButton("LIVE ▸", "Back to live").apply {
            textSize = 11f
            visibility = View.GONE
            setOnClickListener { seekToLiveEdge() }
        }
        compactTime = transportButton("LIVE", "Playback time").apply {
            textSize = 10f
            typeface = Typeface.create("sans-serif", Typeface.BOLD)
            setSingleLine(true)
            setPadding(dp(2), 0, dp(2), 0)
            maxWidth = dp(110)
        }
        compactSeek = SeekBar(this).apply {
            max = 1000
            progress = 0
            // A 3dp line + 10dp thumb, never a huge green filled rectangle.
            val track = GradientDrawable().apply {
                cornerRadius = dp(2).toFloat()
                setSize(dp(100), dp(3))
                setColor(Color.rgb(98, 105, 103))
            }
            val filledTrack = GradientDrawable().apply {
                cornerRadius = dp(2).toFloat()
                setSize(dp(100), dp(3))
                setColor(Color.rgb(71, 229, 158))
            }
            progressDrawable = LayerDrawable(arrayOf(
                track, ClipDrawable(filledTrack, Gravity.LEFT, ClipDrawable.HORIZONTAL)
            )).apply {
                setId(0, android.R.id.background)
                setId(1, android.R.id.progress)
                // Intrinsic size does not constrain the SeekBar layer bounds.
                for (layer in 0..1) {
                    setLayerHeight(layer, dp(3))
                    setLayerGravity(layer, Gravity.CENTER_VERTICAL)
                }
            }
            thumb = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setSize(dp(10), dp(10))
                setColor(Color.WHITE)
            }
            splitTrack = false
            setPadding(dp(2), 0, dp(2), 0)
            contentDescription = "Seek video"
            setOnSeekBarChangeListener(object : SeekBar.OnSeekBarChangeListener {
                override fun onProgressChanged(seekBar: SeekBar?, value: Int, fromUser: Boolean) {
                    // Viewer-25: scrub preview; seek happens on release.
                    if (!fromUser) return
                    val exo = player ?: return
                    if (intent.getBooleanExtra("statsForNerds", false)) {
            val routeHost = runCatching {
                URI(routeOverrides[selectedServerIndex]
                    ?: sources.optJSONObject(selectedServerIndex)?.optString("url").orEmpty()).host
            }.getOrNull().orEmpty()
            val route = if (routeHost.contains("vercel")) "backup" else "direct"
            showStatus("line ${selectedServerIndex + 1}/${sources.length()} · $route · " +
                "${exo.videoSize.width}x${exo.videoSize.height} · " +
                "${bandwidthMeter.bitrateEstimate / 1000} kbps")
        }
        val state = dvrState(exo)
                    if (state.seekable) {
                        val target = state.durationMs * value / 1000L
                        compactTime.text = if (state.isLive)
                            "-" + ((state.durationMs - target) / 1000).toString() + "s"
                        else "Seek " + (target / 1000).toString() + "s"
                        compactSeek.contentDescription =
                            "Seek to " + (target / 1000).toString() + " seconds"
                    }
                }
                override fun onStartTrackingTouch(seekBar: SeekBar?) {
                    controlsHideRunnable?.let { playerView.removeCallbacks(it) }
                }
                override fun onStopTrackingTouch(seekBar: SeekBar?) {
                    val exo = player
                    if (exo != null) {
                        val state = dvrState(exo)
                        if (state.seekable) {
                            exo.seekTo((state.durationMs * progress / 1000L)
                                .coerceIn(0L, state.durationMs))
                        }
                    }
                    setControlsVisible(true)
                }
            })
        }
        settingsButton = overlayButton("⚙").apply {
            textSize = 16f
            background = null
            visibility = View.VISIBLE
            contentDescription = "Resolution audio and playback speed"
            setOnClickListener { showPlaybackSettings(); setControlsVisible(true) }
        }
        for (view in listOf(rewindButton, compactPlay, forwardButton)) {
            compactControls.addView(view, LinearLayout.LayoutParams(dp(36), dp(40)))
        }
        // V18: Back-to-live is actually attached (was created but never
        // added, while status text told users to tap LIVE).
        compactControls.addView(liveButton, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT, dp(40)))
        compactControls.addView(compactTime, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT, dp(40)))
        compactControls.addView(compactSeek, LinearLayout.LayoutParams(0, dp(40), 1f))
        compactControls.addView(settingsButton, LinearLayout.LayoutParams(dp(36), dp(40)))
        videoHost.addView(compactControls, FrameLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, dp(40), Gravity.BOTTOM
        ))
        tickerRunnable = object : Runnable {
            override fun run() {
                if (isFinishing || isDestroyed) return
                // V3-34: ticker stops entirely while controls are hidden,
                // backgrounded, or in PiP; setControlsVisible/onResume
                // restart it.
                val pip = Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
                    isInPictureInPictureMode
                if (controlsVisible && activityResumed && !pip) {
                    updateCompactControls()
                    playerView.postDelayed(this, 450L)
                }
            }
        }
        playerView.post(tickerRunnable!!)
        fun layoutPlayer() {
            if (root.width <= 0 || root.height <= 0) return
            val layoutKey = "${root.width}x${root.height}|$controlsVisible|" +
                visibleServerIndices().size
            if (layoutKey == lastLayoutKey) return
            lastLayoutKey = layoutKey
            val landscape = root.width > root.height
            val hasLines = visibleServerIndices().size > 1
            val portraitHeight = (root.width * 9f / 16f).toInt()
                .coerceAtMost(root.height.coerceAtLeast(dp(120)))
            // Both orientation modes paint picture TOP; topbar and rail are
            // overlays. Neither reserves black layout space when hidden.
            topBar.layoutParams = (topBar.layoutParams as FrameLayout.LayoutParams).apply {
                gravity = Gravity.TOP
                topMargin = 0
            }
            topBar.background = topBarGradient
            topBar.visibility = if (controlsVisible) View.VISIBLE else View.GONE
            videoHost.layoutParams = (videoHost.layoutParams as FrameLayout.LayoutParams).apply {
                width = ViewGroup.LayoutParams.MATCH_PARENT
                height = if (landscape) root.height else portraitHeight
                gravity = Gravity.TOP
                topMargin = 0
            }
            serverRailScroll.layoutParams =
                (serverRailScroll.layoutParams as FrameLayout.LayoutParams).apply {
                    width = ViewGroup.LayoutParams.MATCH_PARENT
                    height = dp(34)
                    gravity = Gravity.BOTTOM
                    bottomMargin = dp(40)
                }
            serverRailScroll.visibility = if (hasLines && controlsVisible) View.VISIBLE else View.GONE
            if (::settingsPanel.isInitialized) positionSettingsPanel(root, landscape)
        }
        root.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> layoutPlayer() }
        root.post { layoutPlayer(); applyDisplayMode() }
        renderServerRail()

        // Single tap: show ALL controls, second tap: hide ALL immediately.
        // Without another touch, every overlay fades out after exactly 7s.
        playerView.setOnClickListener {
            if (controlsLocked) {
                // F1#34 locked: first tap only offers unlock via status.
                showStatus(playerText("Controls locked — open settings to unlock", "Controls lock ထားသည်"))
                setControlsVisible(true)
            } else if (::settingsPanel.isInitialized && settingsPanel.visibility == View.VISIBLE) {
                closeSettingsMenu()
                setControlsVisible(true)
            } else {
                setControlsVisible(!controlsVisible)
            }
        }
        val playerTapDetector = GestureDetector(this, object : GestureDetector.SimpleOnGestureListener() {
            override fun onDown(event: MotionEvent): Boolean = true
            override fun onSingleTapUp(event: MotionEvent): Boolean = playerView.performClick()
            // F1#33 double-tap left/right seek 10s (highlights).
            override fun onDoubleTap(event: MotionEvent): Boolean {
                if (controlsLocked) return true
                val delta = if (event.x < playerView.width / 2) -10_000L else 10_000L
                seekByMs(delta)
                return true
            }
        })
        playerView.setOnTouchListener { _, event ->
            playerTapDetector.onTouchEvent(event)
            true
        }
        playerView.post { setControlsVisible(true) }
        // B1#15 sleep timer from Viewer settings.
        val sleepMinutes = intent.getIntExtra("sleepTimerMinutes", 0)
        if (sleepMinutes > 0) {
            val runnable = Runnable {
                player?.pause()
                showStatus(playerText("Sleep timer: paused", "Sleep timer: ရပ်ထားသည်"))
                setControlsVisible(true)
            }
            sleepRunnable = runnable
            playerView.postDelayed(runnable, sleepMinutes * 60_000L)
        }
        // F1#45 stats overlay text in the status line on demand.
        if (intent.getBooleanExtra("statsForNerds", false)) {
            showStatus("line ${selectedServerIndex + 1}/${sources.length()}")
        }

        statusText = TextView(this).apply {
            setTextColor(Color.WHITE)
            textSize = 14f
            gravity = Gravity.CENTER
            setPadding(dp(14), dp(10), dp(14), dp(10))
            setBackgroundColor(Color.argb(165, 0, 0, 0))
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
            visibility = View.GONE
        }

        root.addView(
            statusText,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER
            )
        )
        // Viewer-1: persistent Retry + Choose line in the terminal state.
        terminalActions = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            visibility = View.GONE
        }
        val retryButton = overlayButton(playerText("Retry", "ပြန်စမ်းမယ်")).apply {
            contentDescription = "Retry current line"
            setOnClickListener {
                autoFallbackTried.clear()
                routeOverrides.clear()
                routeLicenseOverrides.clear()
                terminalActions.visibility = View.GONE
                playServer(selectedServerIndex)
            }
        }
        val chooseButton = overlayButton(playerText("Choose line", "လိုင်းရွေးမယ်")).apply {
            contentDescription = "Choose another line"
            setOnClickListener { showServerMenu() }
        }
        for (button in listOf(retryButton, chooseButton)) {
            button.setPadding(dp(14), 0, dp(14), 0)
            button.background = GradientDrawable().apply {
                cornerRadius = dp(999).toFloat()
                setColor(Color.argb(220, 18, 27, 31))
            }
        }
        terminalActions.addView(retryButton,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(40)).apply {
                marginEnd = dp(10)
            })
        terminalActions.addView(chooseButton,
            LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, dp(40)))
        root.addView(
            terminalActions,
            FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT,
                ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.CENTER
            ).apply { topMargin = dp(96) }
        )

        // Web-style settings are a dark native overlay, not Android PopupMenu.
        // Add last so the panel remains above playback/status without replacing Media3.
        buildSettingsPanel(root)

        // The VIDEO stays truly edge-to-edge. Only tappable chrome is moved
        // away from cutout pixels, so a left/right camera hole cannot cover
        // Back, Fit/Full/Zoom, transport or the selected line controls.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            root.setOnApplyWindowInsetsListener { _, insets ->
                val cutout = insets.displayCutout
                val landscape = resources.configuration.orientation ==
                    Configuration.ORIENTATION_LANDSCAPE
                val safeLeft = if (landscape) cutout?.safeInsetLeft ?: 0 else 0
                val safeRight = if (landscape) cutout?.safeInsetRight ?: 0 else 0
                val safeTop = if (!landscape) cutout?.safeInsetTop ?: 0 else 0
                topBar.setPadding(dp(7) + safeLeft, dp(2) + safeTop,
                    dp(7) + safeRight, dp(2))
                compactControls.setPadding(dp(4) + safeLeft, 0,
                    dp(4) + safeRight, 0)
                serverRail.setPadding(dp(7) + safeLeft, dp(2),
                    dp(7) + safeRight, dp(2))
                // Settings are anchored to END; keep their close control
                // visible if the camera cutout sits on the right instead.
                displayCutoutSafeRight = safeRight
                if (::settingsPanel.isInitialized && root.width > 0) {
                    positionSettingsPanel(root, landscape)
                }
                insets
            }
            root.requestApplyInsets()
        }

        // Run immersive-mode and playback only after the view hierarchy exists.
        root.post {
            safeHideSystemBars()
            root.requestApplyInsets()
            playServer(selectedServerIndex)
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) safeHideSystemBars()
    }

    private fun clearControlsHideTimer() {
        if (!::playerView.isInitialized) return
        controlsHideRunnable?.let { playerView.removeCallbacks(it) }
        controlsHideRunnable = null
    }

    private fun setControlsVisible(visible: Boolean) {
        controlsVisible = visible
        if (::topBar.isInitialized)
            topBar.visibility = if (visible) View.VISIBLE else View.GONE
        if (::compactControls.isInitialized)
            compactControls.visibility = if (visible) View.VISIBLE else View.GONE
        if (::serverRailScroll.isInitialized)
            serverRailScroll.visibility =
                if (visible && visibleServerIndices().size > 1) View.VISIBLE else View.GONE
        clearControlsHideTimer()
        if (visible && ::playerView.isInitialized) {
            tickerRunnable?.let {
                playerView.removeCallbacks(it)
                playerView.post(it)
            }
            val task = Runnable {
                if (!isFinishing && !isDestroyed &&
                    (!::settingsPanel.isInitialized ||
                     settingsPanel.visibility != View.VISIBLE)) {
                    setControlsVisible(false)
                }
            }
            controlsHideRunnable = task
            playerView.postDelayed(task, controlsHideDelayMs)
        }
    }

    private fun updateCompactControls() {
        if (!::compactControls.isInitialized) return
        val exo = player ?: return
        compactPlay.text = if (exo.isPlaying) "Ⅱ" else "▶"
        fun time(milliseconds: Long): String {
            val seconds = milliseconds.coerceAtLeast(0) / 1000
            return if (seconds >= 3600) String.format(
                Locale.US, "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60
            ) else String.format(Locale.US, "%d:%02d", seconds / 60, seconds % 60)
        }
        val state = dvrState(exo)
        // Replay controls disabled (not fake) on non-seekable live.
        rewindButton.isEnabled = state.seekable
        forwardButton.isEnabled = state.seekable
        rewindButton.alpha = if (state.seekable) 1f else 0.4f
        forwardButton.alpha = if (state.seekable) 1f else 0.4f
        rewindButton.contentDescription = if (state.seekable)
            "Back 5 seconds" else "Replay unavailable on this live line"
        liveButton.visibility =
            if (state.showBackToLive) View.VISIBLE else View.GONE
        if (!state.seekable) {
            compactTime.text = if (state.isLive) "● LIVE"
                else time(state.positionMs)
            compactSeek.isEnabled = false
            compactSeek.progress = 0
        } else if (state.isLive) {
            compactTime.text = if (state.showBackToLive)
                "-${time(state.behindLiveMs)}" else "● LIVE"
            compactSeek.isEnabled = true
            compactSeek.progress = ((state.positionMs * 1000L) / state.durationMs)
                .toInt().coerceIn(0, 1000)
        } else {
            compactTime.text = "${time(state.positionMs)} / ${time(state.durationMs)}"
            compactSeek.isEnabled = true
            compactSeek.progress = ((state.positionMs * 1000L) / state.durationMs)
                .toInt().coerceIn(0, 1000)
        }
    }

    // Live replay / DVR (mirrors lib/dvr_window.dart constants).
    // Replay exists only when the stream exposes a seekable window
    // (HLS sliding/DVR playlist, DASH timeShiftBufferDepth). Media3
    // reports that via Timeline.Window.isSeekable + duration; a plain
    // live edge has neither, and seeking there only stalls playback,
    // so controls stay LIVE/disabled instead of faking replay.
    private data class DvrState(
        val seekable: Boolean,
        val isLive: Boolean,
        val durationMs: Long,
        val positionMs: Long
    ) {
        val behindLiveMs: Long
            get() = if (isLive && seekable)
                (durationMs - positionMs).coerceAtLeast(0L) else 0L
        val showBackToLive: Boolean get() = behindLiveMs > 10_000L
    }

    private fun dvrState(exo: ExoPlayer): DvrState {
        val timeline = exo.currentTimeline
        var windowSeekable = false
        var windowLive = exo.isCurrentMediaItemLive
        var windowDuration = exo.duration
        if (!timeline.isEmpty && exo.currentMediaItemIndex in 0 until timeline.windowCount) {
            val window = timeline.getWindow(exo.currentMediaItemIndex, Timeline.Window())
            windowSeekable = window.isSeekable
            windowLive = window.isLive
            if (window.durationMs != C.TIME_UNSET) windowDuration = window.durationMs
        }
        val duration = if (windowDuration == C.TIME_UNSET) 0L else windowDuration
        val position = exo.currentPosition.coerceAtLeast(0L)
        // <20s windows are segment jitter, not replay.
        val seekable = windowSeekable && duration >= 20_000L
        return DvrState(seekable, windowLive, duration,
            if (seekable) position.coerceAtMost(duration) else position)
    }

    private fun seekByMs(deltaMs: Long) {
        val exo = player ?: return
        val state = dvrState(exo)
        if (!state.seekable) return
        exo.seekTo((state.positionMs + deltaMs).coerceIn(0L, state.durationMs))
        updateCompactControls()
        setControlsVisible(true)
    }

    private fun seekToLiveEdge() {
        val exo = player ?: return
        // Default position is the live edge; seeking to duration can
        // overshoot into segments that do not exist yet and stall.
        exo.seekToDefaultPosition()
        exo.play()
        updateCompactControls()
        setControlsVisible(true)
    }

    private fun streamMimeType(url: String): String {
        val path = url.substringBefore('?').lowercase(Locale.US)
        return when {
            path.endsWith(".m3u8") -> "application/x-mpegURL"
            path.endsWith(".mpd") -> "application/dash+xml"
            path.endsWith(".mp4") -> "video/mp4"
            else -> "video/*"
        }
    }

    // Cast fallback: true Chromecast needs the Cast SDK, a registered
    // receiver and an unprotected stream the receiver can fetch itself.
    // These lines are tokenized and often ClearKey/header-bound, so a
    // receiver would fail even with the SDK. The working path is the
    // system chooser: TV/vendor players, VLC/MX and share targets that
    // can open the line directly. User-initiated only.
    private fun protectedLine(): Boolean {
        val source = sources.optJSONObject(selectedServerIndex)
        val url = routeOverrides[selectedServerIndex]
            ?: source?.optString("url").orEmpty()
        // V-34 (partial remainder): also user-agent/key/token-query lines,
        // matching the Dart isProtectedShareLine guard.
        val tokenQuery = Regex(
            "[?&](token|signature|sig|expires|key|auth|access_token|hdnts|hdnea)=",
            RegexOption.IGNORE_CASE
        ).containsMatchIn(url)
        return url.contains("/p/") || tokenQuery ||
            url.substringAfter("://", "").substringBefore("/").contains("@") ||
            !source?.optString("referer").isNullOrBlank() ||
            !source?.optString("origin").isNullOrBlank() ||
            !source?.optString("userAgent").isNullOrBlank() ||
            !source?.optString("user_agent").isNullOrBlank() ||
            !source?.optString("keyId").isNullOrBlank() ||
            !source?.optString("key_id").isNullOrBlank() ||
            !source?.optString("keyData").isNullOrBlank() ||
            !source?.optString("key_data").isNullOrBlank() ||
            source?.optBoolean("hasClearKey") == true ||
            source?.optBoolean("has_clearkey") == true ||
            !source?.optString("clearkeyLicenseUrl").isNullOrBlank() ||
            !source?.optString("clearkey_license_url").isNullOrBlank()
    }

    private fun openOnTvOrExternal() {
        val url = routeOverrides[selectedServerIndex]
            ?: sources.optJSONObject(selectedServerIndex)?.optString("url").orEmpty()
        if (!url.startsWith("https://") || protectedLine()) {
            showStatus(playerText("This protected line cannot be opened in another app",
                "ဒီ protected line ကို အခြား app တွင် ဖွင့်မရပါ"))
            return
        }
        val view = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(android.net.Uri.parse(url), streamMimeType(url))
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        try {
            startActivity(Intent.createChooser(view,
                playerText("Watch on TV / external player",
                    "TV / အပြင် player တွင် ကြည့်ရန်")))
            emitPlaybackEvent("external player opened",
                mapOf("mime" to streamMimeType(url)))
        } catch (_: Exception) {
            showStatus(playerText("No TV or external player app found",
                "TV / အပြင် player app မတွေ့ပါ"))
        }
    }

    private fun shareStreamLink() {
        val url = routeOverrides[selectedServerIndex]
            ?: sources.optJSONObject(selectedServerIndex)?.optString("url").orEmpty()
        if (!url.startsWith("https://") || protectedLine()) {
            showStatus(playerText("This protected line cannot be shared",
                "ဒီ protected line ကို share မရပါ"))
            return
        }
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, url)
            putExtra(Intent.EXTRA_SUBJECT,
                intent?.getStringExtra("title").orEmpty())
        }
        try {
            startActivity(Intent.createChooser(send,
                playerText("Share stream link", "Stream link မျှဝေရန်")))
        } catch (_: Exception) {
            showStatus(playerText("No app can share this link",
                "မျှဝေရန် app မတွေ့ပါ"))
        }
    }

    private fun playServer(index: Int, recoveringSameLine: Boolean = false) {
        if (index !in 0 until sources.length()) return
        pendingFallback?.let { if (::playerView.isInitialized) playerView.removeCallbacks(it) }
        pendingFallback = null
        stopProgressCheck()
        playbackGeneration += 1
        selectedServerIndex = index
        renderServerRail()
        val source = sources.optJSONObject(index) ?: return
        val url = routeOverrides[index] ?: source.optString("url").trim()
        if (url.isBlank()) {
            tryNextServer("Empty stream URL")
            return
        }

        sameLineRecoveryUsed = recoveringSameLine
        // Faster watchdog when another line/route can take over; a lone
        // line keeps the patient timeout for slow Myanmar networks.
        val hasAlternative = hasPendingRoute(index) || sources.length() > 1
        progressWatchdog = PlaybackProgressWatchdog(
            startupTimeoutMs = when {
                hasPendingRoute(index) -> 8000L
                hasAlternative -> 14000L
                else -> 20000L
            },
            progressTimeoutMs = if (hasAlternative) 15000L else 25000L
        )
        openingStartedAt = SystemClock.elapsedRealtime()
        progressWatchdog.resetBaseline(openingStartedAt, 0L)
        startedReported = false
        bufferingStartedAt = null
        suspendedAt = if (activityResumed) null else openingStartedAt
        // Viewer-27: manual quality choice is preserved across line
        // switches and re-applied when the new line exposes that height.
        closeSettingsMenu()
        qualityOptions.clear()
        // V36: track labels from the previous line must not go stale.
        selectedAudioLabel = null
        selectedSubtitleLabel = null
        if (::terminalActions.isInitialized) terminalActions.visibility = View.GONE
        statusText.setOnClickListener(null)
        statusText.isClickable = false
        showStatus(playerText("Opening ${serverLabel(index)}…", "${serverLabel(index)} ဖွင့်နေပါတယ်…"))

        // V3-33: reuse the ExoPlayer across line/route switches instead
        // of recreating it (and its buffers) every recovery.
        playerView.player = null
        player?.stop()
        player?.clearMediaItems()

        try {
            val headers = mutableMapOf<String, String>()
            // V19: sanitise every header value, not only User-Agent.
            fun safeHeader(value: String): String? = value.trim()
                .takeIf { it.isNotBlank() && it.length <= 1024 &&
                    !it.contains('\r') && !it.contains('\n') }
            safeHeader(source.optString("referer"))?.let { headers["Referer"] = it }
            safeHeader(source.optString("origin"))?.let { headers["Origin"] = it }
            val userAgent = source.optString("userAgent").trim()
            if (userAgent.isNotBlank() && userAgent.length <= 1024 &&
                !userAgent.contains('\r') && !userAgent.contains('\n')) headers["User-Agent"] = userAgent

            val httpFactory = DefaultHttpDataSource.Factory()
                // V3-33: HTTPS lines must never downgrade to HTTP via a
                // redirect; HTTP lines may still upgrade to HTTPS.
                .setAllowCrossProtocolRedirects(
                    !url.startsWith("https://", ignoreCase = true))
                .setConnectTimeoutMs(10000)
                .setReadTimeoutMs(12000)
                .setDefaultRequestProperties(headers)

            val mediaSourceFactory = DefaultMediaSourceFactory(httpFactory)
            val itemBuilder = MediaItem.Builder().setUri(url)
            when (source.optString("streamType", "auto").lowercase()) {
                "dash", "mpd" -> itemBuilder.setMimeType(MimeTypes.APPLICATION_MPD)
                "hls", "m3u8" -> itemBuilder.setMimeType(MimeTypes.APPLICATION_M3U8)
            }

            val keyId = source.optString("keyId").trim()
            val keyData = source.optString("keyData").trim()
            // Backend-3: stream lists no longer carry inline key_data.
            // Prefer a legacy inline pair when the server still sends
            // one; otherwise use the session license URL as the
            // ClearKey license server. Media3 fetches the JWK lazily,
            // only when this line actually needs a key, and the URL
            // host was already rewritten to the playing route in Dart.
            val licenseUrl = (routeLicenseOverrides[index]
                ?: source.optString("clearkeyLicenseUrl")
                    .ifBlank { source.optString("clearkey_license_url") })
                .trim()
            val trustedLicenseUrl = licenseUrl.takeIf { candidate ->
                runCatching {
                    val parsed = URI(candidate)
                    parsed.scheme == "https" && parsed.userInfo == null &&
                        parsed.host in setOf(
                            "football-api.nyeinchanaung.us.ci",
                            "football-api.nyeinchanaung.ccwu.cc",
                            "football-public-api.nyeinchanaung75299-eng.workers.dev",
                            "nca25-live-relay.vercel.app",
                            "nca-network-backup-test.vercel.app"
                        ) &&
                        parsed.path?.matches(
                            Regex("^/p/[^/]+/clearkey$")
                        ) == true
                }.getOrDefault(false)
            }
            if (keyId.isNotBlank() && keyData.isNotBlank()) {
                val clearKeyJson = "{\"keys\":[{\"kty\":\"oct\",\"kid\":\"${toBase64Url(keyId)}\",\"k\":\"${toBase64Url(keyData)}\"}],\"type\":\"temporary\"}"
                val callback = LocalMediaDrmCallback(clearKeyJson.toByteArray(Charsets.UTF_8))
                val drm = DefaultDrmSessionManager.Builder()
                    .setPlayClearSamplesWithoutKeys(true)
                    .setMultiSession(false)
                    .setUuidAndExoMediaDrmProvider(C.CLEARKEY_UUID, FrameworkMediaDrm.DEFAULT_PROVIDER)
                    .build(callback)
                mediaSourceFactory.setDrmSessionManagerProvider { drm }
                itemBuilder.setDrmConfiguration(MediaItem.DrmConfiguration.Builder(C.CLEARKEY_UUID).build())
            } else if (trustedLicenseUrl != null) {
                // No Referer/Origin headers: the encrypted session
                // token in the path is the authorization.
                val licenseFactory = DefaultHttpDataSource.Factory()
                    .setConnectTimeoutMs(8000)
                    .setReadTimeoutMs(8000)
                val callback = HttpMediaDrmCallback(
                    trustedLicenseUrl, licenseFactory
                )
                val drm = DefaultDrmSessionManager.Builder()
                    .setPlayClearSamplesWithoutKeys(true)
                    .setMultiSession(false)
                    .setUuidAndExoMediaDrmProvider(C.CLEARKEY_UUID, FrameworkMediaDrm.DEFAULT_PROVIDER)
                    .build(callback)
                mediaSourceFactory.setDrmSessionManagerProvider { drm }
                itemBuilder.setDrmConfiguration(
                    MediaItem.DrmConfiguration.Builder(C.CLEARKEY_UUID)
                        .setLicenseUri(trustedLicenseUrl)
                        .build()
                )
            }

            val selector = trackSelector ?: DefaultTrackSelector(this)
            trackSelector = selector
            // Data-saver counts as metered for buffering and caps the
            // adaptive rendition unless the user picks a quality manually.
            if (forcedQualityHeight == null) {
                // V2-37: Auto keeps the data-saver cap; only an explicit
                // manual quality choice lifts it.
                selector.parameters = selector.buildUponParameters()
                    .setMaxVideoSize(if (dataSaver) 854 else Int.MAX_VALUE,
                        if (dataSaver) 480 else Int.MAX_VALUE)
                    .setMaxVideoBitrate(if (dataSaver) 1_200_000 else Int.MAX_VALUE)
                    .build()
            }
            val metered = dataSaver || runCatching {
                val manager = getSystemService(
                    android.net.ConnectivityManager::class.java)
                val caps = manager?.getNetworkCapabilities(manager.activeNetwork)
                caps != null && !caps.hasCapability(
                    android.net.NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
            }.getOrDefault(false)
            val exo = player ?: ExoPlayer.Builder(this)
                .setTrackSelector(selector)
                .setBandwidthMeter(bandwidthMeter)
                .setLoadControl(DefaultLoadControl.Builder()
                    .setBufferDurationsMs(
                        if (metered) 6000 else 8000,
                        if (metered) 12000 else 20000, 700, 1500)
                    .build())
                .setAudioAttributes(AudioAttributes.DEFAULT, true)
                .setHandleAudioBecomingNoisy(true)
                .build()
            player = exo

            val generation = playbackGeneration
            activeGeneration = generation
            // V-33/V2-36: one listener for the reused player, ever.
            if (playerListener == null) {
                val listener = object : Player.Listener {
                    fun currentPlayback(): Boolean =
                        activeGeneration == playbackGeneration && player != null &&
                            pendingFallback == null && !isFinishing && !isDestroyed

                override fun onVideoSizeChanged(videoSize: androidx.media3.common.VideoSize) {
                    if (currentPlayback()) updatePipParams()
                }

                override fun onTracksChanged(tracks: Tracks) {
                    if (!currentPlayback()) return
                    rebuildQualityOptions(tracks)
                }

                override fun onRenderedFirstFrame() {
                    if (!currentPlayback()) return
                    val active = activityResumed && (player?.playWhenReady == true) &&
                        (player?.playbackSuppressionReason ?: Player.PLAYBACK_SUPPRESSION_REASON_NONE) == Player.PLAYBACK_SUPPRESSION_REASON_NONE
                    updatePlaybackTiming(active)
                    if (!firstFrameReported) {
                        firstFrameReported = true
                        val elapsed = System.currentTimeMillis() - watchTappedAtMs
                        if (watchTappedAtMs > 0L && elapsed in 0L..300000L) {
                            emitPlaybackEvent("playback first frame", mapOf("tap_to_first_frame_ms" to elapsed))
                        }
                    }
                    progressWatchdog.rendered(SystemClock.elapsedRealtime(), (player?.currentPosition ?: 0L))
                    if (active) reportPlaybackProgress()
                }

                override fun onPositionDiscontinuity(
                    oldPosition: Player.PositionInfo,
                    newPosition: Player.PositionInfo,
                    reason: Int
                ) {
                    if (!currentPlayback()) return
                    progressWatchdog.resetBaseline(SystemClock.elapsedRealtime(), (player?.currentPosition ?: 0L))
                    lastSamplePosition = (player?.currentPosition ?: 0L)
                }

                override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                    if (!currentPlayback()) return
                    updatePipParams()
                    updatePlaybackTiming(activityResumed && playWhenReady)
                    progressWatchdog.resetBaseline(SystemClock.elapsedRealtime(), (player?.currentPosition ?: 0L))
                }

                override fun onPlaybackStateChanged(playbackState: Int) {
                    if (!currentPlayback()) return
                    when (playbackState) {
                        Player.STATE_READY -> {
                            if (progressWatchdog.started) hideStatus()
                        }
                        Player.STATE_BUFFERING -> {
                            showStatus(playerText("Buffering…", "ဗီဒီယို ခဏစောင့်ပါ…"))
                            beginBuffering()
                        }
                        Player.STATE_ENDED -> {
                            showStatus("Stream ended")
                            emitPlaybackEvent("playback ended")
                            stopProgressCheck()
                            // Finite videos may end normally. Only a confirmed
                            // live timeline is recovered automatically.
                            if (activityResumed && (player?.playWhenReady == true) && (player?.isCurrentMediaItemLive == true)) {
                                recoverOrFallback("Live stream ended")
                            }
                        }
                    }
                }

                override fun onPlayerError(error: PlaybackException) {
                    if (!currentPlayback()) return
                    emitPlaybackEvent(
                        "playback line failed",
                        mapOf("error_code" to error.errorCode)
                    )
                    // V-14: recoverable error gets same-line retry first.
                    recoverOrFallback("Server unavailable")
                }
                }
                playerListener = listener
                exo.addListener(listener)
            }

            player = exo
            playerView.player = exo
            // Media3 1.4.1 has no MediaItem.Builder.setStartPositionMs;
            // the setMediaItem(item, startPositionMs) overload is the
            // supported restore-position route on the pinned version.
            val restorePositionMs = pendingRestorePositionMs
            pendingRestorePositionMs = 0L
            // Per-line media source (headers/DRM factory) on the reused
            // player instance.
            val mediaSource =
                mediaSourceFactory.createMediaSource(itemBuilder.build())
            if (restorePositionMs > 0L) {
                exo.setMediaSource(mediaSource, restorePositionMs)
            } else {
                exo.setMediaSource(mediaSource)
            }
            exo.prepare()
            exo.playWhenReady = true
            startProgressCheck(exo, generation)
        } catch (t: Throwable) {
            emitPlaybackEvent(
                "playback line failed",
                mapOf("error_code" to t.javaClass.simpleName)
            )
            tryNextServer("Server unavailable")
        }
    }

    private fun beginBuffering() {
        if (!activityResumed || player?.playWhenReady != true || bufferingStartedAt != null) return
        bufferingStartedAt = SystemClock.elapsedRealtime()
        bufferingPhase = if (startedReported) "rebuffer" else "startup"
        emitPlaybackEvent("playback buffering", mapOf("phase" to bufferingPhase))
    }

    private fun appendSessionSources(json: String) {
        val updated = try { JSONArray(json) } catch (_: Exception) { return }
        // V-13: identity-set merge; reordered prefix no longer rejects
        // late backups. Existing selection/order/credentials preserved.
        val identityFields = arrayOf("id", "lineId", "linkId", "url", "streamType", "referer", "origin", "userAgent", "keyId", "keyData", "clearkeyLicenseUrl", "routeFallbackUrl", "routeFallbackLicenseUrl", "routeFallback2Url", "routeFallback2LicenseUrl")
        fun identity(source: org.json.JSONObject): String =
            identityFields.joinToString("\u0001") { source.optString(it) }
        val known = mutableSetOf<String>()
        for (i in 0 until sources.length()) {
            sources.optJSONObject(i)?.let { known.add(identity(it)) }
        }
        var changed = false
        for (i in 0 until updated.length()) {
            val source = updated.optJSONObject(i) ?: continue
            if (source.optString("url").isBlank()) continue
            if (known.add(identity(source))) {
                sources.put(source)
                changed = true
            }
        }
        if (changed) renderServerRail()
    }

    private fun reportPlaybackProgress() {
        val now = SystemClock.elapsedRealtime()
        if (!startedReported) {
            startedReported = true
            emitPlaybackEvent("playback started", mapOf("startup_ms" to (now - openingStartedAt).coerceAtLeast(0L)))
        }
        bufferingStartedAt?.let {
            emitPlaybackEvent("playback buffering ended", mapOf(
                "phase" to bufferingPhase,
                "buffering_ms" to (now - it).coerceAtLeast(0L)
            ))
            bufferingStartedAt = null
        }
        hideStatus()
    }

    private fun updatePlaybackTiming(active: Boolean) {
        val now = SystemClock.elapsedRealtime()
        if (!active) {
            if (suspendedAt == null) suspendedAt = now
        } else {
            suspendedAt?.let {
                val inactiveMs = (now - it).coerceAtLeast(0L)
                openingStartedAt += inactiveMs
                bufferingStartedAt = bufferingStartedAt?.plus(inactiveMs)
            }
            suspendedAt = null
        }
    }

    private fun startProgressCheck(exo: ExoPlayer, generation: Int) {
        stopProgressCheck()
        var showedSlowStartupActions = false
        val check = object : Runnable {
            override fun run() {
                if (generation != playbackGeneration || player !== exo || isFinishing || isDestroyed) return
                val active = activityResumed && exo.playWhenReady &&
                    exo.playbackSuppressionReason == Player.PLAYBACK_SUPPRESSION_REASON_NONE
                updatePlaybackTiming(active)
                val position = exo.currentPosition
                val beforeStarted = progressWatchdog.started
                val progressed = position > lastSamplePosition
                val timedOut = progressWatchdog.sample(SystemClock.elapsedRealtime(), position, active)
                lastSamplePosition = position
                if (active && progressWatchdog.started && (!beforeStarted || progressed)) reportPlaybackProgress()
                if (active && exo.playbackState == Player.STATE_BUFFERING) beginBuffering()
                if (active && progressWatchdog.started && progressWatchdog.stalledForMs(SystemClock.elapsedRealtime()) >= 2000L) {
                    beginBuffering()
                }
                if (active && !startedReported && !showedSlowStartupActions &&
                    progressWatchdog.stalledForMs(SystemClock.elapsedRealtime()) >= 5000L) {
                    showedSlowStartupActions = true
                    showStatus("Still connecting… Tap the status for options")
                    statusText.setOnClickListener {
                        if (!startedReported && generation == playbackGeneration) showServerMenu()
                    }
                    setControlsVisible(true)
                }
                if (active && timedOut) {
                    beginBuffering()
                    recoverOrFallback(if (startedReported) "Playback stalled" else "Stream startup timed out")
                    return
                }
                playerView.postDelayed(this, 500L)
            }
        }
        lastSamplePosition = exo.currentPosition
        progressCheck = check
        playerView.postDelayed(check, 500L)
    }

    private var lastSamplePosition = 0L

    private fun stopProgressCheck() {
        progressCheck?.let { if (::playerView.isInitialized) playerView.removeCallbacks(it) }
        progressCheck = null
    }

    // A route is not a second line. Try it once for this line and session,
    // before marking the real stream failed or changing the chooser selection.
    private fun hasPendingRoute(index: Int): Boolean {
        val source = sources.optJSONObject(index) ?: return false
        return when (routeStage[index] ?: 0) {
            0 -> !source.optString("routeFallbackUrl").isBlank()
            1 -> !source.optString("routeFallback2Url").isBlank()
            else -> false
        }
    }

    private fun tryPlaybackRoute(): Boolean {
        val index = selectedServerIndex
        if (!hasPendingRoute(index)) return false
        val stage = routeStage[index] ?: 0
        val fallback = sources.optJSONObject(index)
            ?.optString(if (stage == 0) "routeFallbackUrl" else "routeFallback2Url")
            ?: return false
        // V19: fallback route must stay on a fixed protected host.
        val fallbackHost = runCatching { URI(fallback).host }.getOrNull()
        if (fallbackHost !in setOf(
                "football-api.nyeinchanaung.us.ci",
                "football-api.nyeinchanaung.ccwu.cc",
                "football-public-api.nyeinchanaung75299-eng.workers.dev",
                "nca25-live-relay.vercel.app",
                "nca-network-backup-test.vercel.app"
            )) return false
        routeStage[index] = stage + 1
        routeOverrides[index] = fallback
        // Backend-3: keep the license request on the fallback route.
        val fallbackLicense = sources.optJSONObject(index)
            ?.optString(if (stage == 0) "routeFallbackLicenseUrl" else "routeFallback2LicenseUrl")
            ?.trim().orEmpty()
        if (fallbackLicense.isNotBlank()) {
            routeLicenseOverrides[index] = fallbackLicense
        } else {
            routeLicenseOverrides.remove(index)
        }
        emitPlaybackEvent("playback route fallback", mapOf(
            "route" to if (runCatching { URI(fallback).host }.getOrNull() == "nca25-live-relay.vercel.app") "vercel" else "cloudflare"
        ))
        playServer(index)
        return true
    }

    private fun recoverOrFallback(reason: String) {
        stopProgressCheck()
        if (tryPlaybackRoute()) return
        if (!sameLineRecoveryUsed) {
            emitPlaybackEvent("playback recovery", mapOf(
                "reason" to reason,
                "phase" to if (startedReported) "rebuffer" else "startup",
                "attempt" to 1
            ))
            showStatus("$reason • reconnecting…")
            playServer(selectedServerIndex, recoveringSameLine = true)
        } else {
            emitPlaybackEvent("playback line failed", mapOf(
                "error_code" to if (reason == "Live stream ended") "LIVE_STREAM_ENDED" else "PLAYBACK_PROGRESS_TIMEOUT",
                "phase" to if (startedReported) "rebuffer" else "startup"
            ))
            tryNextServer(reason)
        }
    }

    private fun tryNextServer(message: String) {
        stopProgressCheck()
        if (tryPlaybackRoute()) return
        autoFallbackTried.add(selectedServerIndex)
        renderServerRail()
        // V-14: ranked fallback health -> format -> data-saver -> priority.
        fun rank(i: Int): Long {
            val source = sources.optJSONObject(i)
            val health = source?.optInt("healthScore", 50) ?: 50
            val format = when (source?.optString("streamType")) {
                "hls" -> 3; "dash" -> 2; else -> 1
            }
            val height = source?.optInt("height", 0) ?: 0
            val resolution = if (dataSaver && height in 1..480) 2
                else if (!dataSaver && height >= 720) 2 else 1
            val priority = source?.optInt("priority", 999) ?: 999
            return health * 1000000L + format * 10000L +
                resolution * 1000L - priority
        }
        val order = (0 until sources.length())
            .filter { it != selectedServerIndex }
            .sortedByDescending { rank(it) }
        for (i in order) {
            if (!autoFallbackTried.contains(i)) {
                val from = selectedServerIndex
                emitPlaybackEvent(
                    "playback auto fallback",
                    mapOf(
                        "from_index" to from,
                        "to_index" to i
                    )
                )
                showStatus(playerText(
                    "Line ${selectedServerIndex + 1} failed, trying Line ${i + 1}…",
                    "လိုင်း ${selectedServerIndex + 1} မရပါ၊ လိုင်း ${i + 1} စမ်းနေသည်…"))
                statusText.announceForAccessibility(
                    "Line ${selectedServerIndex + 1} failed, trying Line ${i + 1}")
                val generation = playbackGeneration
                val fallback = object : Runnable {
                    override fun run() {
                        if (generation != playbackGeneration || isFinishing || isDestroyed) return
                        if (!activityResumed || player?.playWhenReady == false) {
                            playerView.postDelayed(this, 1000L)
                            return
                        }
                        pendingFallback = null
                        playServer(i)
                    }
                }
                pendingFallback?.let { playerView.removeCallbacks(it) }
                pendingFallback = fallback
                playerView.postDelayed(fallback, 250)
                return
            }
        }
        showStatus(playerText("No working line",
            "ဗီဒီယို ဖွင့်မရပါ"))
        statusText.accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_ASSERTIVE
        statusText.announceForAccessibility(
            "Playback failed. Retry or choose another line.")
        if (::terminalActions.isInitialized) terminalActions.visibility = View.VISIBLE
        setControlsVisible(true)
        clearControlsHideTimer()
        statusText.setOnClickListener { showServerMenu() }
        // V36: keep failed markers in the chooser at terminal state;
        // only an explicit Retry clears them.
        renderServerRail()
    }

    private fun visibleServerIndices(): List<Int> =
        (0 until sources.length()).filter { index ->
            sources.optJSONObject(index)?.optString("transport") !in setOf("vercel-fallback", "cloudflare-fallback")
        }

    private fun displayServerIndex(): Int {
        val source = sources.optJSONObject(selectedServerIndex) ?: return selectedServerIndex
        if (source.optString("transport") !in setOf("vercel-fallback", "cloudflare-fallback")) return selectedServerIndex
        val originalId = source.optString("id").removeSuffix("-vpn-free").removeSuffix("-cloudflare-alt")
        return visibleServerIndices().firstOrNull {
            sources.optJSONObject(it)?.optString("id") == originalId
        } ?: selectedServerIndex
    }

    private fun showServerMenu() {
        clearControlsHideTimer()
        val indices = visibleServerIndices()
        val labels = indices.map { i ->
            serverLabel(i) + "\n" + listOf(
                safeLineResolution(i), safeLineFormat(i),
                when {
                    autoFallbackTried.contains(i) ->
                        playerText("Failed", "မအောင်မြင်")
                    i == displayServerIndex() ->
                        playerText("Current", "လက်ရှိ")
                    else -> ""
                }
            ).filter { it.isNotEmpty() }.joinToString(" · ")
        }.toTypedArray()
        val dialog = AlertDialog.Builder(this, android.R.style.Theme_Material_Light_Dialog_Alert)
        val adapter = object : ArrayAdapter<String>(
            dialog.context, android.R.layout.simple_list_item_single_choice, labels
        ) {
            override fun getView(position: Int, convertView: View?, parent: ViewGroup): View {
                val row = super.getView(position, convertView, parent) as TextView
                row.textSize = 14f
                row.setTextColor(Color.rgb(27, 27, 27))
                return row
            }
        }
        dialog
            .setTitle(playerText("Choose line", "လိုင်းရွေးမယ်"))
            .setSingleChoiceItems(adapter, indices.indexOf(displayServerIndex())) { dialog, position ->
                selectServer(indices[position])
                dialog.dismiss()
                setControlsVisible(true)
            }
            .setNeutralButton(playerText("Retry", "ပြန်စမ်းမယ်")) { _, _ ->
                autoFallbackTried.clear()
                routeOverrides.clear()
                routeLicenseOverrides.clear()
                playServer(selectedServerIndex)
                setControlsVisible(true)
            }
            .setNegativeButton(playerText("Close", "ပိတ်မယ်")) { _, _ -> setControlsVisible(true) }
            .setOnDismissListener { setControlsVisible(true) }
            .show()
    }

    private fun selectServer(index: Int) {
        if (index !in 0 until sources.length() || index == selectedServerIndex) return
        autoFallbackTried.clear()
        MainActivity.emitPlayerEvent(
            "playback line selected",
            mapOf(
                "selected_index" to index,
                "line_count" to sources.length()
            )
        )
        playServer(index)
    }

    private fun serverLabel(index: Int): String {
        val source = sources.optJSONObject(index)
        val raw = source?.optString("label")
            ?.trim()
            .orEmpty()
            .ifEmpty { source?.optString("resolution")?.trim().orEmpty() }
        val name = raw.replaceFirst(
            Regex("""(?i)^[^•·\n]{1,90}\s+(?:vs\.?|v)\s+[^•·\n]{1,90}\s*[•·]\s*(.+)$"""),
            "$1"
        ).trim()
        val unsafe = name.length > 80 ||
            Regex("[/?:=&@\\\\]").containsMatchIn(name) ||
            Regex("(?i)\\b(?:referer|origin|authorization|token|key|kid)\\s*[:=]")
                .containsMatchIn(name) ||
            Regex("(?i)\\b[0-9a-f]{24,}\\b").containsMatchIn(name)
        return if (name.isEmpty() || unsafe) "Line ${index + 1}"
            else name.replaceFirst(Regex("""(?i)^\s*([^·•|]+?)\s*[·•|]\s*\1(?=\s*[·•|]|$)"""), "$1").trim()
    }

    private fun safeLineResolution(index: Int): String {
        val raw = sources.optJSONObject(index)?.optString("resolution").orEmpty().trim()
        return if (raw.matches(Regex("(?i)^(?:[0-9]{3,4}p|auto|sd|hd|fhd|uhd|4k)$"))) raw else ""
    }

    private fun safeLineFormat(index: Int): String {
        val source = sources.optJSONObject(index) ?: return ""
        val declared = source.optString("streamType")
            .ifBlank { source.optString("stream_type") }.lowercase(Locale.ROOT)
        return when (declared) {
            "hls", "m3u8" -> "HLS"
            "dash", "mpd" -> "DASH"
            "flv" -> "FLV"
            "mp4" -> "MP4"
            else -> {
                // Fallback only when the source did not declare a type.
                // Never put a raw URL, query token, or secret in the UI.
                val url = source.optString("url").lowercase(Locale.ROOT)
                when {
                    ".m3u8" in url -> "HLS"
                    ".mpd" in url -> "DASH"
                    ".flv" in url -> "FLV"
                    ".mp4" in url -> "MP4"
                    else -> ""
                }
            }
        }
    }

    private fun renderServerRail() {
        if (!::serverRail.isInitialized || !::serverRailScroll.isInitialized) return
        serverRail.removeAllViews()
        // Only the current line stays over the picture; full names are in the chooser.
        val shownIndex = displayServerIndex()
        val current = TextView(this).apply {
            text = "✓ ${serverLabel(shownIndex)} · ${safeLineFormat(shownIndex)}   ▾ Change line"
            textSize = 10.5f
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(10), 0, dp(10), 0)
            setSingleLine(true)
            ellipsize = TextUtils.TruncateAt.END
            maxWidth = resources.displayMetrics.widthPixels - dp(16)
            contentDescription = "Current line ${serverLabel(selectedServerIndex)}. Change line"
            // One flat chip only: no green stroke frame inside a second
            // rail layer, and 30dp so it never overlaps the transport row.
            background = GradientDrawable().apply {
                cornerRadius = dp(999).toFloat()
                setColor(Color.argb(170, 0, 0, 0))
            }
            setOnClickListener { showServerMenu() }
        }
        serverRail.addView(current, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.WRAP_CONTENT, dp(30)
        ))
    }

    private fun rebuildQualityOptions(tracks: Tracks) {
        val best = linkedMapOf<String, QualityOption>()
        for (group in tracks.groups) {
            if (group.type != C.TRACK_TYPE_VIDEO) continue
            for (trackIndex in 0 until group.length) {
                if (!group.isTrackSupported(trackIndex)) continue
                val format = group.getTrackFormat(trackIndex)
                val height = format.height
                if (height <= 0) continue
                val bitrate = format.bitrate
                val width = format.width.coerceAtLeast(0)
                val label = if (bitrate > 0)
                    "${width} × ${height} • ${String.format(Locale.US, "%.2f", bitrate / 1000000.0)} Mbps"
                    else "${height}p"
                val option = QualityOption(label, group, trackIndex, height, bitrate)
                best["${width}x${height}@${bitrate}"] = option
            }
        }
        qualityOptions = best.values.sortedWith(
            compareByDescending<QualityOption> { it.height }.thenByDescending { it.bitrate }
        ).toMutableList()
        // Re-apply a preserved manual quality on the new line, or say so.
        val wantedHeight = forcedQualityHeight
        val match = if (wantedHeight == null) null
            else qualityOptions.firstOrNull { it.height == wantedHeight }
        if (wantedHeight != null && match != null) {
            trackSelector?.let { selector ->
                selector.parameters = selector.buildUponParameters()
                    .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
                    .setOverrideForType(
                        TrackSelectionOverride(match.group.mediaTrackGroup, match.trackIndex))
                    .build()
            }
            forcedQualityLabel = match.label
        } else if (wantedHeight != null && qualityOptions.isNotEmpty()) {
            forcedQualityLabel = null
            forcedQualityHeight = null
            showStatus(playerText(
                "Quality reset to Auto on this line",
                "ဒီလိုင်းတွင် quality ကို Auto ပြန်ထားသည်"))
            statusText.announceForAccessibility("Quality reset to Auto")
        }

    }

    // Web reference: dark, compact, tabbed PLAYER SETTINGS dialog with a
    // real close X, compact system-font rows and selected green checkmarks.
    // Only the controls are native views; Media3 and its track selector stay intact.
    private fun buildSettingsPanel(root: FrameLayout) {
        settingsPanel = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            visibility = View.GONE
            elevation = dp(14).toFloat()
            background = GradientDrawable().apply {
                cornerRadius = dp(16).toFloat()
                setColor(Color.rgb(18, 18, 18))
                setStroke(dp(1), Color.rgb(71, 72, 83))
            }
            clipToPadding = false
            contentDescription = "Player settings"
        }

        val header = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(9), dp(7), dp(9), dp(4))
        }
        val back = overlayButton("←").apply {
            textSize = 16f
            contentDescription = "Back to video settings"
            setOnClickListener {
                if (settingsSection == "video") closeSettingsMenu()
                else openSettingsMenu("video")
            }
        }
        val heading = TextView(this).apply {
            text = "PLAYER SETTINGS"
            textSize = 12f
            typeface = Typeface.create("sans-serif", Typeface.BOLD)
            letterSpacing = 0.02f
            setTextColor(Color.rgb(189, 189, 189))
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(6), 0, dp(6), 0)
        }
        val close = overlayButton("✕").apply {
            textSize = 16f
            contentDescription = "Close player settings"
            setOnClickListener { closeSettingsMenu() }
        }
        header.addView(back, LinearLayout.LayoutParams(dp(36), dp(36)))
        header.addView(heading, LinearLayout.LayoutParams(0, dp(36), 1f))
        header.addView(close, LinearLayout.LayoutParams(dp(36), dp(36)))
        settingsPanel.addView(header, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, dp(45)))

        settingsItems = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(7), dp(3), dp(7), dp(7))
        }
        settingsScroll = ScrollView(this).apply {
            isVerticalScrollBarEnabled = false
            isFillViewport = false
            addView(settingsItems, ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        }
        settingsPanel.addView(settingsScroll, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        root.addView(settingsPanel, FrameLayout.LayoutParams(
            dp(335), ViewGroup.LayoutParams.WRAP_CONTENT, Gravity.TOP or Gravity.END
        ).apply {
            topMargin = dp(54)
            rightMargin = dp(8) + displayCutoutSafeRight
        })
    }

    private fun positionSettingsPanel(root: FrameLayout, landscape: Boolean) {
        if (!::settingsPanel.isInitialized) return
        val widthAvailable = (root.width - dp(16) - displayCutoutSafeRight)
            .coerceAtLeast(dp(160))
        val width = if (landscape) {
            minOf(dp(335), widthAvailable, (root.width * 0.48f).toInt().coerceAtLeast(dp(180)))
        } else minOf(dp(335), widthAvailable)
        settingsPanel.layoutParams = (settingsPanel.layoutParams as FrameLayout.LayoutParams).apply {
            this.width = width
            this.height = ViewGroup.LayoutParams.WRAP_CONTENT
            gravity = Gravity.TOP or Gravity.END
            topMargin = if (landscape) dp(50) else dp(54)
            rightMargin = dp(8)
        }
    }

    private fun settingsBackground(selected: Boolean, radius: Int = 8): GradientDrawable =
        GradientDrawable().apply {
            cornerRadius = dp(radius).toFloat()
            setColor(if (selected) Color.rgb(23, 49, 40) else Color.rgb(29, 29, 29))
            setStroke(dp(1), if (selected) Color.rgb(56, 185, 121)
                else Color.rgb(65, 65, 65))
        }

    private fun addSettingsChoice(
        label: String,
        subtitle: String,
        selected: Boolean,
        enabled: Boolean = true,
        onSelect: () -> Unit
    ) {
        val row = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(48)
            setPadding(dp(8), dp(5), dp(8), dp(5))
            background = settingsBackground(selected)
            alpha = if (enabled) 1f else 0.48f
            isClickable = enabled
            isFocusable = enabled
            contentDescription = label + if (selected) ", selected" else ""
            if (enabled) setOnClickListener {
                onSelect()
                closeSettingsMenu()
                updateCompactControls()
            }
        }
        val textColumn = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_VERTICAL
        }
        textColumn.addView(TextView(this).apply {
            text = label
            textSize = 13f
            typeface = Typeface.create("sans-serif", Typeface.BOLD)
            setTextColor(Color.WHITE)
            maxLines = 2
            ellipsize = TextUtils.TruncateAt.END
        })
        textColumn.addView(TextView(this).apply {
            text = subtitle
            textSize = 11.5f
            typeface = Typeface.create("sans-serif", Typeface.NORMAL)
            setTextColor(Color.rgb(189, 189, 189))
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        })
        row.addView(textColumn, LinearLayout.LayoutParams(0,
            ViewGroup.LayoutParams.WRAP_CONTENT, 1f))
        if (selected) row.addView(TextView(this).apply {
            text = "✓"
            textSize = 11f
            typeface = Typeface.create("sans-serif", Typeface.BOLD)
            setTextColor(Color.rgb(143, 227, 185))
            gravity = Gravity.CENTER
        }, LinearLayout.LayoutParams(dp(26), dp(24)))
        settingsItems.addView(row, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT
        ).apply {
            topMargin = dp(3)
            bottomMargin = dp(3)
        })
    }

    private fun showPlaybackSettings() {
        if (!::settingsPanel.isInitialized) return
        if (settingsPanel.visibility == View.VISIBLE) closeSettingsMenu()
        else openSettingsMenu("video")
    }

    private fun closeSettingsMenu() {
        if (::settingsPanel.isInitialized) settingsPanel.visibility = View.GONE
        setControlsVisible(true)
    }

    private fun openSettingsMenu(section: String) {
        if (!::settingsPanel.isInitialized || isFinishing || isDestroyed) return
        settingsSection = section
        settingsItems.removeAllViews()
        val tabs = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(3), 0, dp(5))
        }
        for ((key, label) in listOf(
            "video" to "VIDEO", "audio" to "AUDIO",
            "subtitles" to "SUBTITLES", "speed" to "SPEED"
        )) {
            val active = section == key
            val tab = overlayButton(label).apply {
                textSize = 10f
                background = settingsBackground(active, 7)
                setTextColor(if (active) Color.rgb(143, 227, 185) else Color.WHITE)
                setPadding(dp(2), 0, dp(2), 0)
                contentDescription = label + if (active) ", selected tab" else " tab"
                setOnClickListener { openSettingsMenu(key) }
            }
            tabs.addView(tab, LinearLayout.LayoutParams(0, dp(36), 1f).apply {
                marginEnd = if (key != "speed") dp(3) else 0
            })
        }
        settingsItems.addView(tabs, LinearLayout.LayoutParams(
            ViewGroup.LayoutParams.MATCH_PARENT, dp(42)))
        var choices = 0
        fun choice(label: String, subtitle: String, selected: Boolean,
            enabled: Boolean = true, select: () -> Unit) {
            addSettingsChoice(label, subtitle, selected, enabled, select)
            choices++
        }

        when (section) {
            "video" -> {
                val selector = trackSelector
                val generation = playbackGeneration
                choice("Auto", "Adaptive quality", forcedQualityLabel == null) {
                    if (generation != playbackGeneration || selector == null) return@choice
                    selector.parameters = selector.buildUponParameters()
                        .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
                        .setMaxVideoSize(if (dataSaver) 854 else Int.MAX_VALUE,
                            if (dataSaver) 480 else Int.MAX_VALUE)
                        .setMaxVideoBitrate(if (dataSaver) 1_200_000 else Int.MAX_VALUE).build()
                    forcedQualityLabel = null
                    forcedQualityHeight = null
                    emitPlaybackEvent("playback quality selected", mapOf("quality" to "auto"))
                }
                qualityOptions.forEach { option ->
                    choice(option.label, "Video track", forcedQualityLabel == option.label) {
                        if (generation != playbackGeneration || selector == null) return@choice
                        val override = TrackSelectionOverride(option.group.mediaTrackGroup, option.trackIndex)
                        selector.parameters = selector.buildUponParameters()
                            .clearOverridesOfType(C.TRACK_TYPE_VIDEO)
                            .setMaxVideoSize(Int.MAX_VALUE, Int.MAX_VALUE)
                            .setMaxVideoBitrate(Int.MAX_VALUE)
                            .setOverrideForType(override).build()
                        forcedQualityLabel = option.label
                        forcedQualityHeight = option.height
                        emitPlaybackEvent("playback quality selected",
                            mapOf("quality" to option.label))
                    }
                }
                if (qualityOptions.isEmpty()) {
                    choice("Auto only", "No manual video track exposed by stream.", false, false) {}
                }
                choice(playerText("Lock controls", "Controls lock"), "F1#34", controlsLocked) {
                    controlsLocked = !controlsLocked
                }
                choice(playerText("Audio only", "အသံသာ"), "F1#36 data saver", audioOnly) {
                    audioOnly = !audioOnly
                    val sel = trackSelector
                    if (sel != null) {
                        sel.parameters = sel.buildUponParameters()
                            .setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, audioOnly)
                            .build()
                    }
                    if (::playerView.isInitialized) {
                        playerView.visibility = if (audioOnly) View.INVISIBLE else View.VISIBLE
                    }
                }
                choice(playerText("Report broken line", "Line တိုင်ကြားရန်"), "F5#75", false) {
                    emitPlaybackEvent("broken line reported", mapOf("category" to "player_menu"))
                    showStatus(playerText("Thanks — report saved", "ကျေးဇူးတင်ပါတယ်"))
                }
                choice(playerText("Watch on TV / external player",
                    "TV / အပြင် player"), "VLC/MX/TV apps", false) {
                    openOnTvOrExternal()
                }
                choice(playerText("Share stream link", "Stream link မျှဝေရန်"),
                    playerText("Send this line to another app",
                        "ဒီလိုင်းကို အခြား app သို့ ပို့ရန်"), false) {
                    shareStreamLink()
                }
            }
            "audio" -> {
                val selector = trackSelector
                choice("Auto", "Default audio", selectedAudioLabel == null) {
                    if (selector == null) return@choice
                    selector.parameters = selector.buildUponParameters()
                        .clearOverridesOfType(C.TRACK_TYPE_AUDIO).build()
                    selectedAudioLabel = null
                }
                player?.currentTracks?.groups?.forEach { group ->
                    if (group.type != C.TRACK_TYPE_AUDIO) return@forEach
                    for (i in 0 until group.length) {
                        if (!group.isTrackSupported(i)) continue
                        val format = group.getTrackFormat(i)
                        val language = format.language?.takeIf { it.isNotBlank() } ?: "Track"
                        val label = listOfNotNull(
                            format.label?.takeIf { it.isNotBlank() }, language
                        ).distinct().joinToString(" • ")
                        choice(label, "Audio track", selectedAudioLabel == label) {
                            if (selector == null) return@choice
                            selector.parameters = selector.buildUponParameters()
                                .clearOverridesOfType(C.TRACK_TYPE_AUDIO)
                                .setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, i))
                                .build()
                            selectedAudioLabel = label
                        }
                    }
                }
            }
            "subtitles" -> {
                val selector = trackSelector
                choice("Off", "Disable subtitles", selectedSubtitleLabel == null) {
                    if (selector == null) return@choice
                    selector.parameters = selector.buildUponParameters()
                        .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                        .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true).build()
                    selectedSubtitleLabel = null
                }
                player?.currentTracks?.groups?.forEach { group ->
                    if (group.type != C.TRACK_TYPE_TEXT) return@forEach
                    for (i in 0 until group.length) {
                        if (!group.isTrackSupported(i)) continue
                        val format = group.getTrackFormat(i)
                        val label = format.label?.takeIf { it.isNotBlank() }
                            ?: format.language?.takeIf { it.isNotBlank() }
                            ?: "Subtitles " + (i + 1)
                        choice(label, "Subtitle track", selectedSubtitleLabel == label) {
                            if (selector == null) return@choice
                            selector.parameters = selector.buildUponParameters()
                                .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, false)
                                .clearOverridesOfType(C.TRACK_TYPE_TEXT)
                                .setOverrideForType(TrackSelectionOverride(group.mediaTrackGroup, i))
                                .build()
                            selectedSubtitleLabel = label
                        }
                    }
                }
            }
            else -> {
                val exo = player
                for (speed in listOf(0.5f, 0.75f, 1f, 1.25f, 1.5f, 2f)) {
                    val label = if (speed == 1f) "Normal · 1×" else speed.toString() + "×"
                    choice(label, "Playback speed",
                        exo != null && kotlin.math.abs(exo.playbackParameters.speed - speed) < 0.01f) {
                        exo?.setPlaybackSpeed(speed)
                    }
                }
            }
        }
        settingsPanel.visibility = View.VISIBLE
        setControlsVisible(true)
        // Up to 455dp like Web. Short option lists do not create a blank box.
        val root = settingsPanel.parent as? FrameLayout
        val heightAvailable = root?.height?.takeIf { it > 0 }
            ?: resources.displayMetrics.heightPixels
        val isLandscape = resources.configuration.orientation == Configuration.ORIENTATION_LANDSCAPE
        if (root != null && root.width > 0) positionSettingsPanel(root, isLandscape)
        val maxScroll = minOf(dp(455), (heightAvailable * 0.61f).toInt()
            .coerceAtLeast(dp(90)))
        settingsScroll.layoutParams = (settingsScroll.layoutParams as LinearLayout.LayoutParams).apply {
            height = minOf(maxScroll, dp(56) + choices * dp(56))
        }
        settingsScroll.scrollTo(0, 0)
        compactControls.visibility = View.VISIBLE
    }

    @Deprecated("Deprecated in Android SDK")
    override fun onBackPressed() {
        if (::settingsPanel.isInitialized && settingsPanel.visibility == View.VISIBLE) {
            closeSettingsMenu()
        } else {
            super.onBackPressed()
        }
    }

    private fun toggleDisplayMode() {
        if (!::playerView.isInitialized || !::displayModeButton.isInitialized) return
        displayMode = (displayMode + 1) % 3
        applyDisplayMode()
        // F1#35 remember aspect per match/channel (local only).
        if (matchId.isNotBlank()) {
            getSharedPreferences("nca_player", Context.MODE_PRIVATE).edit()
                .putInt("aspect_$matchId", displayMode).apply()
        }
    }

    private fun applyDisplayMode() {
        if (!::playerView.isInitialized) return
        // Do not crop the score overlay by default; the video host remains a
        // 16:9 frame in portrait, and fullscreen in landscape.
        playerView.resizeMode = when (displayMode) {
            0 -> AspectRatioFrameLayout.RESIZE_MODE_FIT
            1 -> AspectRatioFrameLayout.RESIZE_MODE_FILL
            else -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM
        }
        if (::displayModeButton.isInitialized) {
            displayModeButton.text = when (displayMode) {
                0 -> "Fit"
                1 -> "Full"
                else -> "Zoom"
            }
            displayModeButton.contentDescription = when (displayMode) {
                0 -> "Fit video; tap for Full"
                1 -> "Stretch to fill; tap for Zoom"
                else -> "Crop to fill; tap for Fit"
            }
        }
    }

    private fun playerText(english: String, burmese: String): String {
        // V3-34: honour the in-app manual language, not only device locale.
        val appLanguage = intent?.getStringExtra("language")
        val burmeseUi = when (appLanguage) {
            "my" -> true
            "en" -> false
            else -> resources.configuration.locales[0].language == "my"
        }
        return if (burmeseUi) burmese else english
    }

    private fun showStatus(text: String) {
        runOnUiThread {
            if (::statusText.isInitialized) {
                statusText.text = text
                statusText.visibility = View.VISIBLE
            }
        }
    }

    private fun hideStatus() {
        runOnUiThread {
            if (::statusText.isInitialized) {
                statusText.visibility = View.GONE
                statusText.setOnClickListener(null)
                statusText.isClickable = false
            }
        }
    }

    private fun showFatalError(text: String) {
        // V-33: no audio continuing behind the fatal screen.
        emitSessionEnd()
        runCatching { player?.pause() }
        runCatching { player?.stop() }
        sourceSessions.close(sessionId)
        if (activePlayer.get() === this) activePlayer.clear()
        MainActivity.emitPlayerEvent(
            "playback fatal error",
            mapOf("reason" to text.lineSequence().firstOrNull().orEmpty().take(80))
        )
        val root = FrameLayout(this).apply { setBackgroundColor(Color.BLACK) }
        val message = TextView(this).apply {
            setTextColor(Color.WHITE)
            textSize = 18f
            gravity = Gravity.CENTER
            this.text = "$text\n\nTap to go back"
            setPadding(dp(24), dp(24), dp(24), dp(24))
            setOnClickListener { finish() }
        }
        root.addView(message, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        setContentView(root)
    }

    private fun overlayButton(value: String): TextView {
        return TextView(this).apply {
            text = value
            textSize = 12f
            typeface = Typeface.create("sans-serif", Typeface.BOLD)
            setTextColor(Color.WHITE)
            gravity = Gravity.CENTER
            // Flat glyph only: the filled+stroked square frame is what made
            // back/Fit/rotate look like big boxes on device.
            background = null
            isClickable = true
            isFocusable = true
        }
    }

    private fun safeHideSystemBars() {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                window.setDecorFitsSystemWindows(false)
                window.insetsController?.let { c ->
                    c.hide(
                        WindowInsets.Type.statusBars() or
                            WindowInsets.Type.navigationBars()
                    )
                    c.systemBarsBehavior =
                        WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                }
            } else {
                @Suppress("DEPRECATION")
                window.decorView.systemUiVisibility =
                    View.SYSTEM_UI_FLAG_FULLSCREEN or
                        View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or
                        View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or
                        View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or
                        View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION or
                        View.SYSTEM_UI_FLAG_LAYOUT_STABLE
            }
        } catch (_: Throwable) {
            // Fullscreen behavior is optional; playback should still continue.
        }
    }

    // Viewer-29: native Android picture-in-picture. Entering PiP (Home /
    // recents while playing) keeps video+audio with a play/pause action;
    // leaving the app any other way still pauses cleanly in onPause.
    private fun pipAction(): String = packageName + ".PIP_PLAY_PAUSE"

    private fun registerPipReceiver() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context?, intent: Intent?) {
                val exo = player ?: return
                if (exo.isPlaying) exo.pause() else exo.play()
                updatePipParams()
            }
        }
        pipReceiver = receiver
        try {
            if (Build.VERSION.SDK_INT >= 33) {
                registerReceiver(receiver, IntentFilter(pipAction()),
                    Context.RECEIVER_NOT_EXPORTED)
            } else {
                @Suppress("UnspecifiedRegisterReceiverFlag")
                registerReceiver(receiver, IntentFilter(pipAction()))
            }
        } catch (_: Throwable) {
            pipReceiver = null
        }
    }

    private fun pipParams(): PictureInPictureParams? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return null
        val exo = player
        val playing = exo?.isPlaying == true
        val width = exo?.videoSize?.width ?: 0
        val height = exo?.videoSize?.height ?: 0
        // Android only accepts aspect ratios between 0.418 and 2.39.
        val ratio = if (width > 0 && height > 0) {
            val value = width.toFloat() / height.toFloat()
            when {
                value < 0.42f -> Rational(42, 100)
                value > 2.39f -> Rational(239, 100)
                else -> Rational(width, height)
            }
        } else Rational(16, 9)
        val intent = PendingIntent.getBroadcast(
            this, 0, Intent(pipAction()).setPackage(packageName),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val action = RemoteAction(
            Icon.createWithResource(this,
                if (playing) android.R.drawable.ic_media_pause
                else android.R.drawable.ic_media_play),
            if (playing) "Pause" else "Play",
            if (playing) "Pause" else "Play",
            intent)
        val builder = PictureInPictureParams.Builder()
            .setAspectRatio(ratio)
            .setActions(listOf(action))
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setAutoEnterEnabled(playing)
            builder.setSeamlessResizeEnabled(true)
        }
        return builder.build()
    }

    private fun updatePipParams() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        try {
            pipParams()?.let { setPictureInPictureParams(it) }
        } catch (_: Throwable) {
            // PiP is optional; playback must continue without it.
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            player?.isPlaying == true && !isInPictureInPictureMode) {
            try {
                pipParams()?.let { enterPictureInPictureMode(it) }
            } catch (_: Throwable) {
                // Fall through to the clean-pause policy in onPause.
            }
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        if (isInPictureInPictureMode) {
            // Video only in the small window; system shows PiP actions.
            setControlsVisible(false)
            if (::statusText.isInitialized) statusText.visibility = View.GONE
            if (::terminalActions.isInitialized)
                terminalActions.visibility = View.GONE
        } else {
            setControlsVisible(true)
        }
        updatePipParams()
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putInt("nca_index", selectedServerIndex)
        outState.putLong("nca_position", player?.currentPosition ?: 0L)
        outState.putInt("nca_quality_height", forcedQualityHeight ?: 0)
    }

    private var sessionEndEmitted = false
    private fun emitSessionEnd() {
        if (sessionEndEmitted) return
        sessionEndEmitted = true
        val watched = if (openingStartedAt > 0L)
            ((SystemClock.elapsedRealtime() - openingStartedAt) / 1000L)
                .coerceIn(0L, 86400L) else 0L
        // V-24: highlight resume position for Dart (id/seconds only,
        // never a stream URL); duration lets Dart clear on completion.
        val source = sources.optJSONObject(selectedServerIndex)
        emitPlaybackEvent("playback session ended", mapOf(
            "watched_seconds" to watched,
            "resolution" to "${player?.videoSize?.height ?: 0}p",
            "match_id" to intent.getStringExtra("matchId").orEmpty(),
            "viewer_tab" to source?.optString("viewerTab").orEmpty(),
            "position_seconds" to ((player?.currentPosition ?: 0L) / 1000L),
            "duration_seconds" to
                ((player?.duration ?: 0L).coerceAtLeast(0L) / 1000L)
        ))
    }

    override fun onDestroy() {
        emitSessionEnd()
        backgroundReceiver?.let { try { unregisterReceiver(it) } catch (_: Throwable) {} }
        backgroundReceiver = null
        stopBackgroundPlayback()
        pipReceiver?.let {
            try { unregisterReceiver(it) } catch (_: Throwable) {}
        }
        pipReceiver = null
        clearControlsHideTimer()
        sleepRunnable?.let { if (::playerView.isInitialized) playerView.removeCallbacks(it) }
        sourceSessions.close(sessionId)
        if (activePlayer.get() === this) activePlayer.clear()
        stopProgressCheck()
        pendingFallback?.let { if (::playerView.isInitialized) playerView.removeCallbacks(it) }
        pendingFallback = null
        playbackGeneration += 1
        if (::playerView.isInitialized) playerView.player = null
        player?.release()
        player = null
        trackSelector = null
        super.onDestroy()
    }

    override fun onPause() {
        clearControlsHideTimer()
        // Viewer-29: in PiP the activity is paused but visible; keep
        // playing. Otherwise pause cleanly in background (no unexplained
        // audio / data drain, no media notification in this player).
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N &&
            isInPictureInPictureMode) {
            activityResumed = true
            super.onPause()
            return
        }
        activityResumed = false
        // F1#37 background play: keep audio playing when enabled, with a
        // media notification so it can be paused/stopped (V-33).
        if (intent.getBooleanExtra("backgroundPlay", false)) {
            if (player?.isPlaying == true) showBackgroundNotification()
            super.onPause()
            return
        }
        if (player?.isPlaying == true) {
            pausedForBackground = true
            player?.pause()
        }
        updatePlaybackTiming(false)
        stopProgressCheck()
        pendingFallback?.let { if (::playerView.isInitialized) playerView.removeCallbacks(it) }
        player?.let { progressWatchdog.resetBaseline(SystemClock.elapsedRealtime(), it.currentPosition) }
        super.onPause()
    }

    // V-33 (partial remainder): background play runs as a mediaPlayback
    // foreground service with a MediaSession, so the OS does not kill
    // playback and the user can pause from the notification / system
    // media controls. Any failure falls back to the previous plain
    // ongoing notification; playback itself is never interrupted.
    private fun showBackgroundNotification() {
        val title = intent.getStringExtra("title")
            ?: playerText("Playing", "ဖွင့်ထားသည်")
        runCatching {
            if (mediaSession == null) {
                mediaSession = MediaSession(this, "nca_player").apply {
                    setCallback(object : MediaSession.Callback() {
                        override fun onPause() = pauseFromBackgroundNotification()
                        override fun onStop() = pauseFromBackgroundNotification()
                    })
                    setMetadata(MediaMetadata.Builder()
                        .putString(MediaMetadata.METADATA_KEY_TITLE, title)
                        .build())
                    setPlaybackState(PlaybackState.Builder()
                        .setState(PlaybackState.STATE_PLAYING,
                            player?.currentPosition ?: 0L, 1f)
                        .setActions(PlaybackState.ACTION_PAUSE or
                            PlaybackState.ACTION_STOP)
                        .build())
                    isActive = true
                }
            }
        }
        val serviceIntent = Intent(this, PlaybackForegroundService::class.java)
            .putExtra("title", title)
            .putExtra("text", playerText("Background play", "နောက်ခံတွင် ဖွင့်ထားသည်"))
            .putExtra("pauseLabel", playerText("Pause", "ခဏရပ်"))
        val started = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(serviceIntent)
            } else {
                startService(serviceIntent)
            }
            true
        }.getOrDefault(false)
        if (started) return
        // Fallback: plain ongoing notification (pre-V-33 behaviour).
        runCatching {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE)
                as NotificationManager
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                manager.createNotificationChannel(NotificationChannel(
                    "nca_playback", "Playback",
                    NotificationManager.IMPORTANCE_LOW))
            }
            if (backgroundReceiver == null) {
                val receiver = object : BroadcastReceiver() {
                    override fun onReceive(context: Context?, intent: Intent?) {
                        if (intent?.action == "nca.player.PAUSE") {
                            player?.pause()
                            stopBackgroundPlayback()
                        }
                    }
                }
                backgroundReceiver = receiver
                val filter = IntentFilter("nca.player.PAUSE")
                if (Build.VERSION.SDK_INT >= 33) {
                    registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
                } else {
                    @Suppress("UnspecifiedRegisterReceiverFlag")
                    registerReceiver(receiver, filter)
                }
            }
            val openIntent = PendingIntent.getActivity(
                this, 4101,
                Intent(this, NativePlayerActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            val pauseIntent = PendingIntent.getBroadcast(
                this, 4102, Intent("nca.player.PAUSE").setPackage(packageName),
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                Notification.Builder(this, "nca_playback")
            else @Suppress("DEPRECATION") Notification.Builder(this)
            manager.notify(4101, builder
                .setSmallIcon(android.R.drawable.ic_media_play)
                .setContentTitle(title)
                .setContentText(playerText("Background play", "နောက်ခံတွင် ဖွင့်ထားသည်"))
                .setContentIntent(openIntent)
                .setOngoing(true)
                .addAction(Notification.Action.Builder(
                    android.R.drawable.ic_media_pause,
                    playerText("Pause", "ခဏရပ်"), pauseIntent).build())
                .build())
        }
    }

    private fun stopBackgroundPlayback() {
        runCatching {
            stopService(Intent(this, PlaybackForegroundService::class.java))
        }
        runCatching {
            (getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager)
                ?.cancel(4101)
        }
        runCatching {
            mediaSession?.isActive = false
            mediaSession?.release()
        }
        mediaSession = null
    }

    override fun onResume() {
        super.onResume()
        activityResumed = true
        stopBackgroundPlayback()
        if (pausedForBackground) {
            pausedForBackground = false
            showStatus(playerText(
                "Paused — tap play, or LIVE to jump to live",
                "ရပ်ထားသည် — play နှိပ်ပါ သို့မဟုတ် LIVE နှိပ်ပါ"))
            setControlsVisible(true)
        }
        if (::playerView.isInitialized && controlsVisible) setControlsVisible(true)
        val exo = player ?: return
        updatePlaybackTiming(exo.playWhenReady)
        progressWatchdog.resetBaseline(SystemClock.elapsedRealtime(), exo.currentPosition)
        val fallback = pendingFallback
        if (fallback != null) {
            playerView.removeCallbacks(fallback)
            playerView.postDelayed(fallback, 250L)
        } else if (exo.playbackState == Player.STATE_ENDED) {
            if (exo.playWhenReady && exo.isCurrentMediaItemLive) recoverOrFallback("Live stream ended")
        } else {
            startProgressCheck(exo, playbackGeneration)
        }
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()

    private fun toBase64Url(value: String): String {
        val clean = value.replace(" ", "").trim()
        if (clean.matches(Regex("^[0-9a-fA-F]+$")) && clean.length % 2 == 0) {
            val bytes = ByteArray(clean.length / 2)
            for (i in bytes.indices) {
                val p = i * 2
                bytes[i] = clean.substring(p, p + 2).toInt(16).toByte()
            }
            return Base64.encodeToString(bytes, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
        }
        return clean.replace("+", "-").replace("/", "_").trimEnd('=')
    }
}

// V-33: mediaPlayback foreground service for background play. Declared
// in the generated manifest by scripts/configure_viewer_android.py (and
// customer_build.py) with foregroundServiceType="mediaPlayback".
class PlaybackForegroundService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_PAUSE) {
            NativePlayerActivity.pauseFromBackgroundNotification()
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return START_NOT_STICKY
        }
        val title = intent?.getStringExtra("title") ?: "Playing"
        val text = intent?.getStringExtra("text") ?: "Background play"
        val pauseLabel = intent?.getStringExtra("pauseLabel") ?: "Pause"
        val manager = getSystemService(Context.NOTIFICATION_SERVICE)
            as NotificationManager
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(NotificationChannel(
                "nca_playback", "Playback", NotificationManager.IMPORTANCE_LOW))
        }
        val openIntent = PendingIntent.getActivity(
            this, 4101,
            Intent(this, NativePlayerActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val pauseIntent = PendingIntent.getService(
            this, 4102,
            Intent(this, PlaybackForegroundService::class.java)
                .setAction(ACTION_PAUSE),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            Notification.Builder(this, "nca_playback")
        else @Suppress("DEPRECATION") Notification.Builder(this)
        val notification = builder
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(title)
            .setContentText(text)
            .setContentIntent(openIntent)
            .setOngoing(true)
            .addAction(Notification.Action.Builder(
                android.R.drawable.ic_media_pause, pauseLabel, pauseIntent).build())
            .build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(4101, notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(4101, notification)
        }
        return START_NOT_STICKY
    }

    companion object {
        const val ACTION_PAUSE = "nca.player.PAUSE_SERVICE"
    }
}
