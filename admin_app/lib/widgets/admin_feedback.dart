import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Shared operator feedback helpers (Admin-10/22/28/31/38).
///
/// Every message replaces the current snackbar instead of queueing behind
/// stale ones. Messages with an action (Undo / Details) stay longer.
void showAdminMessage(
  BuildContext context,
  String message, {
  String? actionLabel,
  VoidCallback? onAction,
}) {
  final messenger = ScaffoldMessenger.of(context);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      content: Text(message),
      duration: Duration(seconds: actionLabel == null ? 4 : 8),
      action: actionLabel == null || onAction == null
          ? null
          : SnackBarAction(label: actionLabel, onPressed: onAction),
    ),
  );
}

/// Redact anything that looks like a key/token before showing raw error
/// details, so playback keys can never leak through an error dialog.
String redactedErrorDetails(Object error) {
  var text = error.toString();
  // Structured redaction (A-29): emails, JWTs, URL userinfo/query, key
  // fields and long tokens. Short IDs stay readable for debugging.
  text = text.replaceAll(
      RegExp(r'[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'), '•••@•••');
  text = text.replaceAll(
      RegExp(r'eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+'), '•••jwt•••');
  text = text.replaceAllMapped(
      RegExp(r'(https?://)[^/\s:@]+(?::[^/\s@]*)?@'),
      (m) => '${m[1]}•••@');
  text = text.replaceAllMapped(
      RegExp(r'([?&](?:token|key|sig|signature|auth|expires|exp)=)[^&\s]+',
          caseSensitive: false),
      (m) => '${m[1]}•••');
  // Bearer first: otherwise the authorization pattern eats only the
  // word 'Bearer' and leaves the token behind.
  text = text.replaceAllMapped(
      RegExp(r'(bearer\s+)[A-Za-z0-9._~+/-]+=*', caseSensitive: false),
      (m) => '${m[1]}•••');
  text = text.replaceAllMapped(
      RegExp(
          r'((?:key_id|key_data|authorization|password|secret|refresh_token)["\s:=]+)[^",\s}]+',
          caseSensitive: false),
      (m) => '${m[1]}•••');
  // A2-34: cookie/api-key headers and 32-hex ClearKey values.
  text = text.replaceAllMapped(
      RegExp(
          r'((?:cookie|set-cookie|x-api-key|api[-_]?key|access_token|'
          r'id_token|client_secret|private_key|referer|origin)'
          r'["\s:=]+)[^",\s}]+',
          caseSensitive: false),
      (m) => '${m[1]}•••');
  text = text.replaceAll(RegExp(r'\b[0-9a-fA-F]{32}\b'), '•••');
  text = text.replaceAll(RegExp(r'[A-Za-z0-9+/=_-]{40,}'), '•••');
  return text;
}

/// Plain-language error with a Details action (Admin-10). The raw exception
/// is never the headline message.
void showAdminError(BuildContext context, String plainMessage, Object error) {
  showAdminMessage(
    context,
    plainMessage,
    actionLabel: 'Details',
    onAction: () {
      if (!context.mounted) return;
      final details = redactedErrorDetails(error);
      showDialog<void>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: const Text('Error details'),
          content: SingleChildScrollView(child: SelectableText(details)),
          actions: [
            TextButton.icon(
              onPressed: () =>
                  Clipboard.setData(ClipboardData(text: details)),
              icon: const Icon(Icons.copy_outlined),
              label: const Text('Copy details'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('Close'),
            ),
          ],
        ),
      );
    },
  );
}

/// Standard error panel: icon, plain message, Retry (Admin-22).
class AdminErrorPanel extends StatelessWidget {
  const AdminErrorPanel({
    super.key,
    required this.message,
    required this.onRetry,
    this.retryLabel = 'Retry',
  });

  final String message;
  final VoidCallback onRetry;
  final String retryLabel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off_outlined, size: 40, color: colors.error),
            const SizedBox(height: 12),
            Semantics(
              liveRegion: true,
              child: Text(message, textAlign: TextAlign.center),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(retryLabel),
            ),
          ],
        ),
      ),
    );
  }
}

/// Error-container styling for irreversible actions (Admin-27).
ButtonStyle destructiveFilledStyle(BuildContext context) {
  final colors = Theme.of(context).colorScheme;
  return FilledButton.styleFrom(
    backgroundColor: colors.error,
    foregroundColor: colors.onError,
  );
}

/// Cap content width on desktop/web so forms are not stretched (Admin-23).
class AdminMaxWidth extends StatelessWidget {
  const AdminMaxWidth({super.key, required this.child, this.maxWidth = 860});

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: child,
        ),
      );
}

/// Two form sections side by side on wide screens, stacked on narrow
/// ones (Admin-23). [breakpoint] is the content width, not the screen.
class AdminTwoColumn extends StatelessWidget {
  const AdminTwoColumn({
    super.key,
    required this.first,
    required this.second,
    this.breakpoint = 720,
    this.spacing = 16,
  });

  final Widget first;
  final Widget second;
  final double breakpoint;
  final double spacing;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) =>
            constraints.maxWidth >= breakpoint
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: first),
                      SizedBox(width: spacing),
                      Expanded(child: second),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [first, SizedBox(height: spacing), second],
                  ),
      );
}

/// Live logo preview bound to a URL controller (Admin-8/17). Only HTTPS
/// URLs are fetched; anything else shows the placeholder and a hint.
class AdminLogoPreview extends StatefulWidget {
  const AdminLogoPreview({
    super.key,
    required this.controller,
    this.label = 'Logo preview',
  });

  final TextEditingController controller;
  final String label;
  @override
  State<AdminLogoPreview> createState() => _AdminLogoPreviewState();
}

class _AdminLogoPreviewState extends State<AdminLogoPreview> {
  Timer? _debounce;
  String _debounced = '';
  @override
  void initState() {
    super.initState();
    _debounced = widget.controller.text.trim();
    widget.controller.addListener(_onChanged);
  }
  void _onChanged() {
    _debounce?.cancel();
    // A3-26: fetch only after typing pauses and URL looks complete.
    _debounce = Timer(const Duration(milliseconds: 400), () {
      if (mounted) setState(() => _debounced = widget.controller.text.trim());
    });
  }
  @override
  void dispose() {
    _debounce?.cancel();
    widget.controller.removeListener(_onChanged);
    super.dispose();
  }
  @override
  Widget build(BuildContext context) {
          final label = widget.label;
          final text = _debounced;
          final uri = Uri.tryParse(text);
          final valid = uri != null &&
              uri.scheme == 'https' &&
              uri.host.isNotEmpty &&
              uri.userInfo.isEmpty &&
              !text.contains(RegExp(r'\s'));
          final colors = Theme.of(context).colorScheme;
          return Semantics(
            label: text.isEmpty
                ? '$label: no image URL yet'
                : valid
                    ? '$label preview'
                    : '$label: enter a direct HTTPS image URL',
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerHighest
                        .withValues(alpha: .5),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: colors.outlineVariant),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: valid
                      ? Image.network(
                          text,
                          cacheWidth: 104,
                          fit: BoxFit.contain,
                          semanticLabel: label,
                          errorBuilder: (_, __, ___) => Icon(
                            Icons.broken_image_outlined,
                            color: colors.error,
                          ),
                        )
                      : Icon(
                          Icons.image_outlined,
                          color: colors.onSurfaceVariant,
                        ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    text.isEmpty
                        ? 'No logo yet. Paste an image URL to preview it.'
                        : valid
                            ? 'Logo preview. If the image is blank, check the URL.'
                            : 'Enter a direct image URL to preview the logo.',
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 12,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          );
  }
}

/// Client-side sub-paging over a fixed-size backend page (Admin-29).
/// Choosing a smaller page size slices the already-fetched backend page,
/// so it never adds requests. [pageSize] must divide [backendPageSize].
class AdminSubPaging {
  const AdminSubPaging._();

  static int backendPage(int page, int pageSize, int backendPageSize) =>
      (page * pageSize) ~/ backendPageSize;

  static List<T> slice<T>(
      List<T> backendRows, int page, int pageSize, int backendPageSize) {
    final start = (page * pageSize) % backendPageSize;
    if (start >= backendRows.length) return const [];
    final end = start + pageSize;
    return backendRows.sublist(
        start, end > backendRows.length ? backendRows.length : end);
  }
}

/// Pagination with first/last/jump and tooltips (Admin-29/31). [page] is
/// zero-based; [total] is the full result count for the active filters.
class AdminPagination extends StatelessWidget {
  const AdminPagination({
    super.key,
    required this.page,
    required this.pageSize,
    required this.total,
    required this.shown,
    required this.onPage,
    this.onPageSize,
    this.pageSizeChoices = const [25, 50, 100],
  });

  final int page;
  final int pageSize;
  final int total;
  final int shown;
  final ValueChanged<int> onPage;

  /// When set, a page-size choice is shown (Admin-29).
  final ValueChanged<int>? onPageSize;
  final List<int> pageSizeChoices;

  int get _lastPage => total <= 0 ? 0 : (total - 1) ~/ pageSize;

  Future<void> _jump(BuildContext context) async {
    final controller = TextEditingController(text: '${page + 1}');
    final form = GlobalKey<FormState>();
    void submit(BuildContext dialog) {
      if (form.currentState?.validate() == true) {
        Navigator.pop(dialog, int.tryParse(controller.text.trim()));
      }
    }

    final chosen = await showDialog<int>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Go to page'),
        content: Form(
          key: form,
          child: TextFormField(
            controller: controller,
            autofocus: true,
            keyboardType: TextInputType.number,
            validator: (value) {
              final target = int.tryParse((value ?? '').trim());
              return target == null || target < 1 || target > _lastPage + 1
                  ? 'Enter a page between 1 and ${_lastPage + 1}.'
                  : null;
            },
            decoration: InputDecoration(
              labelText: 'Page (1–${_lastPage + 1}) *',
            ),
            onFieldSubmitted: (_) => submit(dialog),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => submit(dialog),
            child: const Text('Go'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (chosen == null) return;
    final target = (chosen - 1).clamp(0, _lastPage).toInt();
    if (target != page) onPage(target);
  }

  @override
  Widget build(BuildContext context) {
    // Clamp display when filters shrink below the current page (A-64/A-86).
    final safePage = page.clamp(0, _lastPage).toInt();
    final start = total == 0 ? 0 : safePage * pageSize + 1;
    final end = (safePage * pageSize + shown).clamp(0, total).toInt();
    return Semantics(
      container: true,
      label: 'Page ${safePage + 1} of ${_lastPage + 1}, showing $start to $end '
          'of $total results',
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            tooltip: 'First page',
            onPressed: safePage > 0 ? () => onPage(0) : null,
            icon: const Icon(Icons.first_page),
          ),
          IconButton(
            tooltip: 'Previous page',
            onPressed: safePage > 0 ? () => onPage(safePage - 1) : null,
            icon: const Icon(Icons.chevron_left),
          ),
          Flexible(
            child: TextButton(
              onPressed: _lastPage > 0 ? () => _jump(context) : null,
              child: Text(
                '$start–$end of $total · Page ${safePage + 1}/${_lastPage + 1}',
                style: const TextStyle(fontSize: 12),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Next page',
            onPressed: safePage < _lastPage ? () => onPage(safePage + 1) : null,
            icon: const Icon(Icons.chevron_right),
          ),
          IconButton(
            tooltip: 'Last page',
            onPressed: safePage < _lastPage ? () => onPage(_lastPage) : null,
            icon: const Icon(Icons.last_page),
          ),
          if (onPageSize != null)
            Semantics(
              label: 'Results per page',
              child: DropdownButton<int>(
              value: pageSizeChoices.contains(pageSize)
                  ? pageSize
                  : pageSizeChoices.first,
              underline: const SizedBox.shrink(),
              isDense: true,
              style: Theme.of(context).textTheme.bodySmall,
              items: [
                for (final choice in pageSizeChoices)
                  DropdownMenuItem(value: choice, child: Text('$choice/page')),
              ],
              onChanged: (value) {
                if (value != null && value != pageSize) onPageSize!(value);
              },
              ),
            ),
        ],
      ),
    );
  }
}
