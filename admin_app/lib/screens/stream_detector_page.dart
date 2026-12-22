import 'dart:async';

import '../admin_settings.dart'; import '../widgets/admin_chip_row.dart';
import '../widgets/admin_feedback.dart';

import 'dart:convert'; import 'dart:collection';

import 'package:flutter/material.dart'; import '../services/error_logging.dart';
import 'package:flutter/services.dart'; import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../services/stream_detector_service.dart'; import '../services/admin_improvements.dart';
import '../services/hls_detection_session.dart'; import '../services/hls_candidate_verifier.dart';
import '../services/detector_resource_observer.dart';
import '../services/detector_ad_block.dart';
import '../widgets/detector_copy.dart';
import 'live_links_page.dart';
import 'stream_preview_page.dart';

/// Browser-based discovery for streams the admin owns or may distribute.
/// WebView is deliberately left in charge of normal page loading. This feature
/// observes requests, but does not read cookies, DRM keys or auth tokens.
class StreamDetectorPage extends StatefulWidget {
  const StreamDetectorPage({
    super.key,
      this.initialUrl = '',
      this.selectionMode = false,
      this.autoSelectHls = false,
    this.qualityMode = false,
  });
  final String initialUrl;
  final bool selectionMode;

  /// CricHD-only quick flow; other uses of this screen remain unchanged.
  final bool autoSelectHls;
  final bool qualityMode;

  @override
  State<StreamDetectorPage> createState() => _StreamDetectorPageState();
}

class _StreamDetectorPageState extends State<StreamDetectorPage> {
  final _address = TextEditingController();
  InAppWebViewController? _browser;
  String? _currentPage;
  // Host of the URL the admin typed (or tapped through to on purpose).
  // The ad guard measures hijacks against this anchor; _currentPage alone
  // drifts onto whatever page loaded last, including a hijack hop.
  String _intendedHost = '';
  // Server redirects are only honoured while the typed URL's first load is
  // still in flight; after it finishes (or this deadline passes) a
  // cross-site redirect is treated as an ad hop.
  bool _initialLoadDone = true;
  DateTime? _redirectDeadline;
  String? _error;
  int _progress = 0;
  bool _showBrowser = false, _needsBrowser = false, _returning = false;
  // #79 detector filter; starts from the Settings default.
  String _typeFilter = AdminSettings.instance.detectorFilter.value;
  Timer? _browserFallback, _qualityTimer;

  void _scheduleQuality() {
    _qualityTimer?.cancel();
    if (!widget.qualityMode || !_detection.loaded || _returning) return;
    _qualityTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted || !_detection.loaded) return;
      final lines = _streams
          .where((item) => _detection.checks[item.url]?.live == true)
          .toList();
      if (lines.isNotEmpty) _complete(lines);
    });
  }

  void _complete(Object result) {
    if (!mounted || _returning || ModalRoute.of(context)?.isCurrent != true)
      return;
    _returning = true;
    _qualityTimer?.cancel();
    _browserFallback?.cancel();
    Navigator.of(context).pop(result);
  }

  late final HlsDetectionSession _detection;
  List<DetectedStream> get _streams => _detection.streams;
  // A-7: "DASH first" sort-only; only "HLS" filters. A-21: cached sort.
  List<DetectedStream>? _visibleCache;
  int _visibleCacheRevision = -1;
  String _visibleCacheFilter = '';
  List<DetectedStream> get _visibleStreams {
    if (_visibleCache != null &&
        _visibleCacheRevision == _detection.revision &&
        _visibleCacheFilter == _typeFilter) return _visibleCache!;
    final visible = sortDetected(
        _streams.where((s) => _typeFilter != 'hls' || s.type == 'hls').toList(),
        typeOf: (s) => s.type, urlOf: (s) => s.url);
    _visibleCache = visible;
    _visibleCacheRevision = _detection.revision;
    _visibleCacheFilter = _typeFilter;
    return visible;
  }

  Future<void> _resourceEvent(JavaScriptHandlerFunctionData data) async {
    // Only the top-document broker is allowed to deliver child-frame events.
    if (!mounted ||
        !data.isMainFrame ||
        data.args.isEmpty ||
        _currentPage == null)
      return;
    final event = DetectorResourceEvent.parse(data.args.first);
    if (event == null || event.pageUrl != _currentPage) return;
    final epoch = _detection.generation;
    try {
      final token = await _browser?.evaluateJavascript(
        source: 'window.__ncaDetectorDocumentId || null',
      );
      if (!mounted ||
          !_detection.current(epoch) ||
          token != event.documentId ||
          event.pageUrl != _currentPage)
        return;
      // A2-1: child iframes cannot mark streams as page-verified.
      if (event.isTopFrame) _detection.associateMedia(event.mediaUrls, epoch);
      for (final stream in event.streams) {
        // Actual native Referer/Origin, if already observed, take precedence.
        _detection.observe(stream);
      }
    } catch (error, stack) {
      // Navigation/disposal may invalidate the document while a report awaits.
      logCaughtError('stream detector document', error, stack);
    }
  }

  void _resetDetection({String? page, bool loaded = false}) {
    if (page != null) _currentPage = page;
    _detection.reset(documentLoaded: loaded);
  }

  @override
  void initState() {
    super.initState();
    final verifier = HlsCandidateVerifier();
    _detection = HlsDetectionSession(
      verifier: verifier,
      verify: (stream) async {
        final epoch = _detection.generation;
        final result = await verifier.verify(stream);
        if (mounted && _detection.current(epoch) && result.live)
          await _scanPage();
        return result;
      },
      quickSelect: widget.selectionMode && widget.autoSelectHls,
      onChanged: () {
        if (mounted) {
          setState(() {});
          _scheduleQuality();
        }
      },
      onSelected: (stream) {
        if (mounted) {
          _complete(widget.qualityMode ? [stream] : stream);
        }
      },
    );
    if (widget.qualityMode) {
      _browserFallback = Timer(const Duration(seconds: 10), () {
        if (mounted) setState(() => _needsBrowser = true);
      });
    }
    final uri = Uri.tryParse(widget.initialUrl.trim());
    if (uri != null &&
        const {'http', 'https'}.contains(uri.scheme.toLowerCase()) &&
        uri.host.isNotEmpty &&
        uri.userInfo.isEmpty) {
      _address.text = uri.toString();
    }
  }

  @override
  void dispose() {
    _browserFallback?.cancel();
    _qualityTimer?.cancel();
    _scanDebounce?.cancel();
    _detection.dispose();
    _address.dispose();
    super.dispose();
  }

  void _openAddress() {
    var value = _address.text.trim();
    if (value.isEmpty) return;
    if (!value.contains('://')) value = 'https://$value';
    final uri = Uri.tryParse(value);
    if (uri == null ||
        !const {'http', 'https'}.contains(uri.scheme.toLowerCase()) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      setState(() => _error = 'Enter a valid http(s) website URL.');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _error = null;
      _intendedHost = uri.host;
      _initialLoadDone = false;
      _redirectDeadline = DateTime.now().add(const Duration(seconds: 30));
      _resetDetection(page: uri.toString());
    });
    _browser?.loadUrl(urlRequest: URLRequest(url: WebUri(uri.toString())));
  }

  void _capture(String rawUrl, [Map<String, String>? headers]) {
    final stream = DetectedStream.fromRequest(
      rawUrl,
      pageUrl: _currentPage,
      headers: headers,
    );
    if (stream == null || !mounted || _currentPage == null) return;
    _detection.observe(stream, headers: headers);
  }

  Timer? _scanDebounce;
  bool _scanRunning = false;
  // A2-30: coalesce resource-triggered rescans instead of a scan storm.
  void _scheduleScan() {
    _scanDebounce?.cancel();
    _scanDebounce = Timer(const Duration(milliseconds: 800),
        () { if (mounted) _scanPage(); });
  }

  Future<void> _scanPage() async {
    if (_scanRunning) return _scheduleScan();
    _scanRunning = true;
    try { await _scanPageNow(); } finally { _scanRunning = false; }
  }

  Future<void> _scanPageNow() async {
    final browser = _browser;
    final generation = _detection.generation;
    if (browser == null || _currentPage == null) return;
    try {
      // Passive DOM/resource-timing scan for media already loaded by the page.
      // No page fetch/XHR overrides and no user credential extraction.
      final result = await browser.evaluateJavascript(
        source: r'''
        (() => { if(window.__ncaDetectorScan)window.__ncaDetectorScan();
          const urls=new Set(),mediaUrls=new Set();
          const add=(raw)=>{ if(!raw)return;
            try{urls.add(new URL(raw,document.baseURI).href);}catch(e){/* ignore */} };
          document.querySelectorAll('video, video source')
            .forEach(el=>{for(const raw of [el.currentSrc,el.src]){add(raw);
              if(raw)try{mediaUrls.add(new URL(raw,document.baseURI).href)}catch(e){/* ignore */}}});
          if(window.performance&&performance.getEntriesByType)
            performance.getEntriesByType('resource').forEach(e=>add(e.name));
          return {urls:Array.from(urls).slice(0,250),mediaUrls:Array.from(mediaUrls)};
        })()
      ''',
      );
      if (!mounted || generation != _detection.generation) return;
      dynamic decoded = result;
      if (result is String) {
        try {
          decoded = jsonDecode(result);
        } catch (error, stack) {
          logCaughtError('stream detector decode', error, stack);
          decoded = null;
        }
      }
      if (decoded is Map && decoded['urls'] is List) {
        final media = decoded['mediaUrls'];
        if (media is List)
          _detection.associateMedia(media.whereType<String>(), generation);
        for (final item in decoded['urls']) {
          if (item is String) _capture(item);
        }
      }
    } catch (error, stack) {
      // The native Android request observer still works when page JS is denied.
      logCaughtError('stream detector scan', error, stack);
    }
  }

  Future<void> _preview(DetectedStream item) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => StreamPreviewPage(stream: item)),
    );
  }

  Future<void> _useInServer(DetectedStream item) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => LiveLinksPage(
          initialStreamUrl: item.url,
          initialReferer: item.referer,
          initialOrigin: item.origin,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.qualityMode ? 'Finding CricHD links' : 'Stream Detector',
        ),
        actions: [
          IconButton(
            tooltip: 'Clear detected streams',
            onPressed: () => setState(() {
              _resetDetection(page: _currentPage, loaded: _detection.loaded);
            }),
            icon: const Icon(Icons.delete_sweep_outlined),
          ),
        ],
      ),
      body: AdminMaxWidth(
        child: Column(
        children: [
          if (!widget.qualityMode || _showBrowser)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _address,
                          // A-8: typing must not wipe detected streams;
                          // GO (_openAddress) is what resets.
                          onChanged: (_) {
                            if (_error != null) {
                              setState(() => _error = null);
                            }
                          },
                          keyboardType: TextInputType.url,
                          textInputAction: TextInputAction.go,
                          onSubmitted: (_) => _openAddress(),
                          decoration: InputDecoration(
                            labelText: 'Website URL *',
                            hintText: 'https://example.com/watch',
                            isDense: true,
                            prefixIcon: const Icon(Icons.public),
                            errorText: _error,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _openAddress,
                        child: const Text('GO'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 7),
                  Row(
                    children: [
                      TextButton.icon(
                        onPressed: () async {
                          final browser = _browser;
                          if (browser == null ||
                              !await browser.canGoBack()) {
                            return;
                          }
                          if (!mounted) return;
                          setState(() => _resetDetection());
                          await browser.goBack();
                        },
                        icon: const Icon(Icons.arrow_back, size: 18),
                        label: const Text('Back'),
                      ),
                      TextButton.icon(
                        onPressed: () {
                          setState(() {
                            _initialLoadDone = false;
                            _redirectDeadline = DateTime.now().add(
                              const Duration(seconds: 30),
                            );
                            _resetDetection(page: _currentPage);
                          });
                          _browser?.reload();
                        },
                        icon: const Icon(Icons.refresh, size: 18),
                        label: const Text('Reload'),
                      ),
                      if (_progress > 0 && _progress < 100)
                        TextButton.icon(
                            onPressed: () => _browser?.stopLoading(),
                            icon: const Icon(Icons.stop_circle_outlined, size: 18),
                            label: const Text('Stop')),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: _scanPage,
                        icon: const Icon(Icons.radar, size: 18),
                        label: const Text('Rescan'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          if (_progress > 0 && _progress < 100)
            LinearProgressIndicator(value: _progress / 100),
          if (widget.qualityMode && !_showBrowser)
            Padding(
              padding: const EdgeInsets.all(20),
                child: Column(
                  children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 16),
                    Text(
                      _needsBrowser
                    ? 'The source may need verification or Play. Open its browser to continue.'
                          : 'Finding links… Existing browser verification is kept on this device.',
                    ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                    onPressed: () => setState(() => _showBrowser = true),
                    icon: const Icon(Icons.public),
                      label: const Text('Open source browser'),
                    ),
                  ],
                ),
            ),
          SizedBox(
            height: widget.qualityMode && !_showBrowser ? 1
                : (MediaQuery.sizeOf(context).height * 0.38).clamp(200.0, 420.0),
            child: Opacity(
                opacity: widget.qualityMode && !_showBrowser ? 0 : 1,
                child: IgnorePointer(
                    ignoring: widget.qualityMode && !_showBrowser,
                    child: InAppWebView(
                      initialUrlRequest: URLRequest(url: WebUri('about:blank')),
                      initialUserScripts: UnmodifiableListView([
                        UserScript(
                            source: detectorResourceObserver,
                            injectionTime:
                                UserScriptInjectionTime.AT_DOCUMENT_START,
                        forMainFrameOnly: false,
                      ),
                      ]),
                      initialSettings: InAppWebViewSettings(
                        javaScriptEnabled: true,
                        useOnLoadResource: true,
                        useShouldInterceptRequest: true,
                        mediaPlaybackRequiresUserGesture: true,
                        allowsInlineMediaPlayback: true,
                        allowFileAccess: false,
                        allowContentAccess: false,
                        javaScriptCanOpenWindowsAutomatically: false,
                        supportMultipleWindows: false,
                        useShouldOverrideUrlLoading: true,
                      ),
                      shouldOverrideUrlLoading: (controller, action) async {
                        // Block ad/app-promo/gambling hosts and script-driven
                        // main-frame hijacks to another site (for example a
                        // Lazada "Open App" landing or a 1xBet mirror) so
                        // the page being detected is not destroyed. Tapped
                        // links to ordinary sites, typed URLs, same-site
                        // navigation and the typed URL's initial redirect
                        // chain still work.
                        final currentHost =
                            Uri.tryParse(_currentPage ?? '')?.host ?? '';
                        final deadline = _redirectDeadline;
                        final allowRedirect =
                            !_initialLoadDone &&
                            deadline != null &&
                            DateTime.now().isBefore(deadline);
                        final blocked = shouldBlockDetectorNavigation(
                          url: action.request.url,
                          isMainFrame: action.isForMainFrame,
                          currentHost: currentHost,
                          intendedHost: _intendedHost,
                          hasGesture: action.hasGesture,
                          isRedirect: action.isRedirect,
                          allowRedirect: allowRedirect,
                        );
                        if (!blocked &&
                            action.isForMainFrame &&
                            action.hasGesture == true) {
                          // The admin tapped through to a new site on
                          // purpose: it becomes the anchor, and its own
                          // initial redirect chain is honoured.
                          final host = action.request.url?.host ?? '';
                          if (host.isNotEmpty &&
                              detectorSiteDomain(host) !=
                                  detectorSiteDomain(_intendedHost)) {
                            _intendedHost = host;
                            _initialLoadDone = false;
                            _redirectDeadline = DateTime.now().add(
                              const Duration(seconds: 30),
                            );
                          }
                        }
                        return blocked
                            ? NavigationActionPolicy.CANCEL
                            : NavigationActionPolicy.ALLOW;
                      },
                      onCreateWindow: (controller, action) async => false,
                      onWebViewCreated: (controller) {
                        _browser = controller;
                        controller.addJavaScriptHandler(
                          handlerName: 'NcaMediaResources',
                          callback: _resourceEvent,
                        );
                        if (_address.text.isNotEmpty) _openAddress();
                      },
                      onLoadStart: (_, url) {
                        final value = url?.toString();
                        if (value == null) return;
                        setState(() => _resetDetection(page: value));
                        _capture(value);
                      },
                      onProgressChanged: (_, progress) {
                        if (mounted) setState(() => _progress = progress);
                      },
                      // Resource timing also observes late/iframe loads. A callback
                      // only rescans the current document; never copy its raw URL,
                      // which could belong to a page that has already navigated away.
                      onLoadResource: (_, resource) {
                        if (DetectedStream.fromRequest(
                            resource.url?.toString() ?? '',
                          ) !=
                            null) {
                          _scheduleScan();
                        }
                      },
                      onUpdateVisitedHistory: (_, url, __) {
                        final value = url?.toString();
                        if (value == null || value == _currentPage) return;
                        // A-8: hash/query-only SPA changes keep the
                        // detected streams; a new path resets.
                        final oldUri = Uri.tryParse(_currentPage ?? '');
                        final newUri = Uri.tryParse(value);
                        final sameDocument = oldUri != null &&
                            newUri != null &&
                            oldUri.scheme == newUri.scheme &&
                            oldUri.host == newUri.host &&
                            oldUri.path == newUri.path;
                        if (sameDocument) {
                          _currentPage = value;
                          _scheduleScan();
                          return;
                        }
                        setState(
                          () => _resetDetection(
                            page: value,
                            loaded: _detection.loaded,
                          ),
                        );
                        unawaited(_scanPage());
                      },
                      // Android: observe resource URLs, returning null means normal
                      // loading continues. Other platforms rescan the current document after load.
                      shouldInterceptRequest: (_, request) async {
                        _capture(request.url.toString(), request.headers);
                        // Answer known ad/app-promo sub-resources with an
                        // empty response so overlay scripts never load.
                        if (isDetectorBlockedResource(
                          request.url,
                          intendedHost: _intendedHost,
                        )) {
                          return WebResourceResponse(
                            contentType: 'text/plain',
                            data: Uint8List(0),
                          );
                        }
                        return null;
                      },
                      onLoadStop: (_, url) async {
                        // First finished load ends the redirect window: a
                        // cross-site redirect after this is an ad hop.
                        if (url != null && url.scheme != 'about') {
                          _initialLoadDone = true;
                        }
                        if (url?.toString() != _currentPage) return;
                        final generation = _detection.generation;
                        await _scanPage();
                        if (!mounted || generation != _detection.generation)
                          return;
                        _detection.documentFinished(generation);
                        _scheduleQuality();
                      },
                  ),
                ),
              ),
          ),
          if (widget.autoSelectHls && !widget.qualityMode)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 6, 14, 2),
              child: Text(
                _streams.where((stream) => stream.type == 'hls').length > 1
                    ? 'Multiple HLS links found. Choose the correct line below.'
                    : 'Quick detect requires a verified live playlist linked to this page’s video. '
                        'Unverified, finite or ambiguous links remain for manual selection.',
                style: TextStyle(
                  color: colors.onSurfaceVariant,
                  fontSize: 12,
                ),
              ),
            ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14),
            child: Row(
              children: [
                Text(
                  'Detected streams (${_streams.length})',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const Spacer(),
                if (!widget.qualityMode)
                    Text(
                      'Play video above',
                      style: TextStyle(color: colors.onSurfaceVariant),
                    ),
                ],
              ),
            ),
            if (_streams.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: AdminChipRow(
                  selectedIndex: const ['all', 'dash', 'hls'].indexOf(_typeFilter),
                  children: [
                    for (final (value, label) in const [
                      ('all', 'All'), ('dash', 'DASH first'), ('hls', 'HLS')])
                      ChoiceChip(
                        label: Text(label),
                        selected: _typeFilter == value,
                        onSelected: (_) => setState(() => _typeFilter = value),
                      ),
              ],
            ),
          ),
          const SizedBox(height: 5),
          Expanded(
              child: _visibleStreams.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(18),
                      child: Text(
                        widget.qualityMode
                            ? 'Waiting for source links. If the source needs verification or Play, use Open source browser.'
                            : 'Open a website and play an authorized video. '
                                'M3U8, MPD, MP4 and FLV requests will appear here. '
                                'On iOS some network requests are not visible.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                      itemCount: _visibleStreams.length,
                    itemBuilder: (context, index) {
                        final item = _visibleStreams[index];
                      final check = _detection.checks[item.url];
                      return Card(
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Icon(Icons.play_circle_outline),
                                  const SizedBox(width: 8),
                                  Text(
                                    item.type.toUpperCase(),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              if (widget.autoSelectHls && item.type == 'hls')
                                  Text(
                                    check?.note ?? 'Checking playlist…',
                                    style: TextStyle(
                                        color: colors.onSurfaceVariant,
                                      fontSize: 12,
                                    ),
                              ),
                                SelectableText(item.url, maxLines: 2),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: [
                                  OutlinedButton.icon(
                                    onPressed: () => copyDetectedStream(
                                        context,
                                      item,
                                      detectorCopyText(item),
                                      includesHeaders:
                                          AdminSettings.instance.copyFormat
                                                  .value !=
                                              'url',
                                    ),
                                    icon: const Icon(Icons.copy, size: 18),
                                    label: const Text('Copy'),
                                  ),
                                    // #80: copy in App / Telegram / M3U shape.
                                    PopupMenuButton<CopyPreset>(
                                      tooltip: 'Copy format',
                                      onSelected: (preset) => copyDetectedStream(
                                        context,
                                        item,
                                        formatCopyPreset(
                                          preset,
                                          label: detectorLabelFor(item),
                                          url: item.url,
                                          referer: item.referer,
                                          origin: item.origin,
                                        ),
                                        includesHeaders:
                                            preset != CopyPreset.telegram,
                                      ),
                                      itemBuilder: (_) => const [
                                        PopupMenuItem(
                                          value: CopyPreset.app,
                                          child: Text('Copy for App'),
                                        ),
                                        PopupMenuItem(
                                          value: CopyPreset.telegram,
                                          child: Text('Copy for Telegram'),
                                        ),
                                        PopupMenuItem(
                                          value: CopyPreset.m3u,
                                          child: Text('Copy as M3U'),
                                        ),
                                      ],
                                      child: const Padding(
                                        padding: EdgeInsets.all(8),
                                        child: Icon(
                                          Icons.content_copy_outlined,
                                          size: 18,
                                        ),
                                      ),
                                    ),
                                  if (item.referer.isNotEmpty ||
                                      item.origin.isNotEmpty)
                                    OutlinedButton.icon(
                                        onPressed: () => copyDetectedStream(
                                        context,
                                          item,
                                          item.copyDetails,
                                          includesHeaders: true,
                                        ),
                                        icon: const Icon(
                                          Icons.copy_all_rounded,
                                          size: 18,
                                        ),
                                        label: const Text('Copy details'),
                                      ),
                                  OutlinedButton.icon(
                                    onPressed: () => _preview(item),
                                      icon: const Icon(
                                        Icons.play_arrow,
                                        size: 18,
                                      ),
                                    label: const Text('Test'),
                                  ),
                                  FilledButton.icon(
                                    onPressed: () => widget.selectionMode
                                        ? _complete(
                                              widget.qualityMode
                                                  ? [item]
                                                  : item,
                                            )
                                        : _useInServer(item),
                                      icon: const Icon(
                                        Icons.add_link,
                                        size: 18,
                                      ),
                                      label: Text(
                                        widget.selectionMode
                                        ? 'Use line'
                                            : 'Add to Servers',
                                      ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
        ),
      ),
    );
  }
}
