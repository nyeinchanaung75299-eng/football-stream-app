import test from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {execFileSync} from 'node:child_process';

const native = readFileSync('user_app/android_patch/NativePlayerActivity.kt','utf8');
const mainActivity = readFileSync('user_app/android_patch/MainActivity.kt','utf8');
const web = readFileSync('user_app/web/index.html','utf8') + readFileSync('user_app/web/player.js','utf8');
const embedded = readFileSync('scripts/fixtures/embedded_player.html','utf8');

test('Android portrait player is top-aligned and landscape header overlays picture', () => {
  assert.match(native, /height = if \(landscape\) root.height else portraitHeight/);
  assert.match(native, /videoHost\.addView\(\s*serverRailScroll/);
  assert.match(native, /bottomMargin = dp\(40\)/);
  assert.match(native, /topMargin = 0/);
  assert.doesNotMatch(native, /\(root\.height - headerHeight - portraitHeight - railHeight\) \/ 2/);
  assert.match(native, /val portraitHeight = \(root\.width \* 9f \/ 16f\)/);
});

test('Android landscape video extends under a punch-hole camera but buttons stay visible', () => {
  assert.match(native, /LAYOUT_IN_DISPLAY_CUTOUT_MODE_ALWAYS/);
  assert.match(native, /LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES/);
  assert.match(native, /Build.VERSION.SDK_INT >= Build.VERSION_CODES.P/);
  assert.match(native, /root\.setOnApplyWindowInsetsListener/);
  assert.match(native, /cutout\?\.safeInsetLeft/);
  assert.match(native, /cutout\?\.safeInsetRight/);
  assert.match(native, /topBar\.setPadding\(dp\(7\) \+ safeLeft/);
  assert.match(native, /compactControls\.setPadding\(dp\(4\) \+ safeLeft/);
  assert.match(native, /serverRail\.setPadding\(dp\(7\) \+ safeLeft/);
  assert.match(native, /displayCutoutSafeRight/);
  assert.match(native, /window\.setDecorFitsSystemWindows\(false\)/);
  assert.match(native, /height = if \(landscape\) root\.height else portraitHeight/);
  assert.match(native, /1 -> AspectRatioFrameLayout.RESIZE_MODE_FILL/);
  assert.match(native, /else -> AspectRatioFrameLayout.RESIZE_MODE_ZOOM/);
});

test('Native Android settings match the Web header, tab names, font sizes and close X', () => {
  assert.match(native, /text = "PLAYER SETTINGS"/);
  assert.match(native, /overlayButton\("✕"\)/);
  assert.match(native, /"video" to "VIDEO", "audio" to "AUDIO"/);
  assert.match(native, /"subtitles" to "SUBTITLES", "speed" to "SPEED"/);
  assert.match(native, /private fun addSettingsChoice/);
  assert.match(native, /textSize = 12f/);
  assert.match(native, /textSize = 10f/);
  assert.match(native, /Color\.rgb\(56, 185, 121\)/);
  assert.match(native, /text = "✓"/);
  assert.match(native, /private fun closeSettingsMenu/);
  assert.doesNotMatch(native, /PopupMenu\(this, settingsButton\)/);
});

test('Web controls remain on Android Media3 video and retain all four track menus', () => {
  for (const text of ['↶5','15↷','● LIVE','Resolution audio and playback speed',
    'Adaptive quality','Audio track','Subtitle track','Playback speed','Normal · 1×']) {
    assert.ok(native.includes(text), 'Missing: ' + text);
  }
  assert.match(native, /videoHost\.addView\(compactControls/);
  assert.match(native, /C\.TRACK_TYPE_VIDEO/);
  assert.match(native, /C\.TRACK_TYPE_AUDIO/);
  assert.match(native, /C\.TRACK_TYPE_TEXT/);
  assert.match(native, /ExoPlayer\.Builder\(this\)/);
  assert.match(native, /private fun recoverOrFallback/);
});

test('Web Fit Full Zoom button is compact, while iOS maintains its own sizing', () => {
  assert.match(web, /Compact Fit \/ Full \/ Zoom selector/);
  assert.match(web, /#football-player-overlay:not\(\.ios-native-mode\) #football-player-fit\{/);
  assert.match(web, /min-width:34px;max-width:34px;width:34px/);
  assert.match(web, /height:34px;min-height:34px;max-height:34px/);
  assert.match(web, /font-size:11px;font-weight:700/);
  assert.match(embedded, /Compact Fit \/ Full \/ Zoom selector/);
  assert.match(web, /#football-player-overlay\.ios-native-mode #football-player-fit,/);
});

test('seven-second native UI auto-hide toggles all controls and respects settings', () => {
  assert.match(native, /controlsHideDelayMs = 7000L/);
  assert.match(native, /setControlsVisible\(!controlsVisible\)/);
  assert.match(native, /serverRailScroll\.visibility =\s*if \(visible && visibleServerIndices\(\)\.size > 1\)/);
  assert.match(native, /topBar\.visibility = if \(visible\)/);
  assert.match(native, /compactControls\.visibility = if \(visible\)/);
  assert.match(native, /settingsPanel\.visibility != View\.VISIBLE/);
  assert.match(native, /clearControlsHideTimer\(\)/);
});

test('native lines use no TV icon, separate 1080p/HLS/DASH/FLV tags and a slim progress track', () => {
  assert.match(native, /private fun safeLineFormat/);
  for(const type of ['HLS','DASH','FLV','MP4']) assert.ok(native.includes('"'+type+'"'));
  assert.match(native, /textSize = 10f/);

  assert.match(native, /setSingleChoiceItems\(adapter,/);
  assert.match(native, /Change line/);
  assert.match(native, /setLayerHeight\(layer, dp\(3\)\)/);
  assert.doesNotMatch(native, /📺/);
  assert.match(native, /LayerDrawable\(arrayOf/);
  assert.match(native, /ClipDrawable\(filledTrack/);
  assert.match(native, /setSize\(dp\(100\), dp\(3\)\)/);
  assert.doesNotMatch(native, /thumbTintList = ColorStateList\.valueOf\(Color\.rgb\(71, 229, 158\)\)/);
});

test('Web and embedded variants show overlay-only lines with no reserved rail strip', () => {
  for(const html of [web,embedded]) {
    assert.match(html, /<!-- Inside the picture: hiding lines must not reserve a black strip/);
    assert.match(html, /#football-player-video-wrap > #football-player-line-rail/);
    assert.match(html, /controlsTimer=setTimeout\(hideControls,7000\)/);
    assert.match(html, /football-line-chip-format/);
    assert.match(html, /function hideControls/);
    assert.match(html, /setTimeout\(hideControls,7000\)/);
  }
});

const workflow=readFileSync('.github/workflows/build-apks.yml','utf8');
test('Viewer and Admin release version codes are above older installed build 32748', () => {
  // Q3-36: formula lives in scripts/version_code.py (single source);
  // both app builds must call it with the run number.
  const matches=[...workflow.matchAll(/BUILD_NUMBER=\$\(python3 \.\.\/scripts\/version_code\.py "\$GITHUB_RUN_NUMBER"\)/g)];
  assert.equal(matches.length,2);
  const firstBuild=Number(execFileSync('python3',['scripts/version_code.py','1'],{encoding:'utf8'}));
  assert.equal(firstBuild,42001); // Q3-10 arm64-only base 42000
  assert.ok(firstBuild>32748);
  assert.match(workflow,/verify_android_update_signing\.py/);
});

test('Backend-3 ClearKey license URL is used by Android and Web players', () => {
  // Android: legacy inline pair still local, otherwise the session
  // license URL is the Media3 ClearKey license server.
  for (const text of ['LocalMediaDrmCallback', 'HttpMediaDrmCallback(',
    'clearkeyLicenseUrl', 'routeLicenseOverrides',
    'routeFallbackLicenseUrl']) {
    assert.ok(native.includes(text), 'Missing in Android player: ' + text);
  }
  // Web: license JWK fetched lazily and cached, and the same URL is
  // configured as Shaka's ClearKey license server.
  for (const html of [web, embedded]) {
    for (const text of ['function fetchClearKeyLicense',
      "drmConfig.servers={'org.w3.clearkey':licenseUrl}",
      'routeLicenseOverrides', 'hasClearKey']) {
      assert.ok(html.includes(text), 'Missing in Web player: ' + text);
    }
  }
});

test('Android player chrome is truly compact with one flat Change-line chip', () => {
  // 36dp flat top buttons, one-line title, no filled square frame.
  assert.match(native, /topBar\.addView\(back, LinearLayout\.LayoutParams\(dp\(36\), dp\(36\)\)\)/);
  assert.match(native, /displayModeButton,\s*LinearLayout\.LayoutParams\(dp\(36\), dp\(36\)\)/);
  assert.match(native, /topBar\.addView\(rotateButton, LinearLayout\.LayoutParams\(dp\(36\), dp\(36\)\)\)/);
  assert.doesNotMatch(native, /LayoutParams\(dp\(48\), dp\(48\)\)/);
  assert.match(native, /maxLines = 1/);
  // Single flat 30dp chip in a 34dp rail exactly above the 40dp
  // transport row: no green stroke frame, no overlap/clipping.
  assert.match(native, /ViewGroup\.LayoutParams\.WRAP_CONTENT, dp\(30\)/);
  assert.match(native, /MATCH_PARENT, dp\(34\), Gravity\.BOTTOM/);
  assert.doesNotMatch(native, /setStroke\(dp\(1\), Color\.rgb\(56, 216, 138\)\)/);
  assert.match(native, /MATCH_PARENT, dp\(40\), Gravity\.BOTTOM/);
  assert.match(native, /LayoutParams\(dp\(36\), dp\(40\)\)/);
});

test('Android data-saver is forwarded, read and caps adaptive quality', () => {
  assert.match(mainActivity, /putExtra\("dataSaver"/);
  assert.match(native, /getBooleanExtra\("dataSaver", false\)/);
  assert.match(native, /setMaxVideoSize\(854, 480\)/);
  assert.match(native, /setMaxVideoBitrate\(1_200_000\)/);
  // Faster watchdog only when another line/route can take over.
  assert.match(native, /hasAlternative -> 14000L/);
  assert.match(native, /progressTimeoutMs = if \(hasAlternative\) 15000L else 25000L/);
});
