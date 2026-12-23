import 'dart:async';
import '../services/error_logging.dart';

import '../services/admin_identity.dart';
import 'admin_feedback.dart';
import 'package:flutter/material.dart';

class FormExitHandle extends ValueNotifier<bool> {
  FormExitHandle() : super(false);

  void Function()? _resetBaseline;

  /// A2-38: after async population or a successful save/clear, the
  /// current controller text becomes the clean baseline.
  void resetBaseline() => _resetBaseline?.call();
  void savedPop(BuildContext context, [Object? result]) {
    value = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted && ModalRoute.of(context)?.isCurrent == true)
        Navigator.of(context).pop(result);
    });
  }
}

Future<bool> confirmDiscard(BuildContext context) async =>
    await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
                title: const Text('Discard unsaved changes?'),
                content: const Text('Your changes have not been saved.'),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(dialog, false),
                      child: const Text('Keep editing')),
                  FilledButton(
                      style: destructiveFilledStyle(dialog),
                      onPressed: () => Navigator.pop(dialog, true),
                      child: const Text('Discard'))
                ])) ==
    true;

/// Drafts stay in memory only. Sign-out/account change always permits forced
/// private-route closure; a draft confirmation must never retain a session.
class UnsavedChangesGuard extends StatefulWidget {
  const UnsavedChangesGuard(
      {super.key,
      required this.controllers,
      required this.child,
      this.handle,
      this.dirty,
      this.busy = false});
  final List<TextEditingController> controllers;
  final Widget child;
  final FormExitHandle? handle;
  final bool Function()? dirty;
  final bool busy;
  @override
  State<UnsavedChangesGuard> createState() => _UnsavedChangesGuardState();
}

class _UnsavedChangesGuardState extends State<UnsavedChangesGuard> {
  final original = <TextEditingController, String>{};
  String? owner;
  bool bypass = false, asking = false;
  String? user() {
    try {
      return AdminIdentity.userId;
    } catch (error, stack) {
      logCaughtError('unsaved changes guard', error, stack);
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    owner = user();
    for (final c in widget.controllers) {
      original[c] = c.text;
      c.addListener(changed);
    }
    widget.handle?.addListener(changed);
    widget.handle?._resetBaseline = _resetBaseline;
  }

  void _resetBaseline() {
    for (final c in widget.controllers) {
      original[c] = c.text;
    }
    _lastDirty = null;
    changed();
  }

  bool? _lastDirty;
  void changed() {
    // Rebuild only when dirty state flips (A-64), but do it synchronously:
    // PopScope.canPop is read from the last build, so deferring the flip
    // would let Back pop silently right after an edit.
    if (!mounted) return;
    final now = dirty || (widget.handle?.value ?? false);
    if (now != _lastDirty) {
      _lastDirty = now;
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant UnsavedChangesGuard oldWidget) {
    super.didUpdateWidget(oldWidget);
    for (final c in oldWidget.controllers) {
      if (!widget.controllers.contains(c)) c.removeListener(changed);
    }
    for (final c in widget.controllers) {
      if (!oldWidget.controllers.contains(c)) {
        original[c] = c.text;
        c.addListener(changed);
      }
    }
    if (oldWidget.handle != widget.handle) {
      oldWidget.handle?.removeListener(changed);
      if (oldWidget.handle?._resetBaseline == _resetBaseline) {
        oldWidget.handle?._resetBaseline = null;
      }
      widget.handle?.addListener(changed);
      widget.handle?._resetBaseline = _resetBaseline;
    }
  }

  bool get dirty =>
      (widget.dirty?.call() ?? false) ||
      widget.controllers.any((c) => c.text != original[c]);
  @override
  void dispose() {
    for (final c in widget.controllers) c.removeListener(changed);
    widget.handle?.removeListener(changed);
    if (widget.handle?._resetBaseline == _resetBaseline) {
      widget.handle?._resetBaseline = null;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
      canPop: bypass ||
          widget.handle?.value == true ||
          owner != user() ||
          (!dirty && !widget.busy),
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop || asking) return;
        if (widget.busy) {
          ScaffoldMessenger.maybeOf(context)?..hideCurrentSnackBar()..showSnackBar(const SnackBar(
              content: Text(
                  'Save is still running. Please wait for confirmation.')));
          return;
        }
        asking = true;
        final discard = await confirmDiscard(context);
        asking = false;
        if (!discard || !mounted) return;
        setState(() => bypass = true);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && ModalRoute.of(context)?.isCurrent == true)
            Navigator.pop(context, result);
        });
      },
      child: widget.child);
}
