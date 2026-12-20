import 'dart:async';

import 'package:flutter/material.dart';

class PlaybackKeyField extends StatefulWidget {
  const PlaybackKeyField({
    super.key,
    required this.controller,
    required this.label,
    this.enabled = true,
    this.validator,
    this.errorText,
    this.onChanged,
  });

  final TextEditingController controller;
  final String label;
  final bool enabled;
  final String? Function(String?)? validator;
  final String? errorText;
  final ValueChanged<String>? onChanged;

  @override
  State<PlaybackKeyField> createState() => _PlaybackKeyFieldState();
}

class _PlaybackKeyFieldState extends State<PlaybackKeyField> {
  bool _visible = false;
  Timer? _rehide;

  @override
  void dispose() {
    _rehide?.cancel();
    super.dispose();
  }

  void _toggle() {
    setState(() => _visible = !_visible);
    _rehide?.cancel();
    if (_visible) {
      // Auto-re-hide so a revealed key doesn't linger while scrolling.
      _rehide = Timer(const Duration(seconds: 15), () {
        if (mounted) setState(() => _visible = false);
      });
    }
  }

  @override
  Widget build(BuildContext context) => TextFormField(
        controller: widget.controller,
        enabled: widget.enabled,
        validator: widget.validator,
        obscureText: !_visible || !widget.enabled,
        onChanged: widget.onChanged,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          labelText: widget.label,
          errorText: widget.errorText,
          suffixIcon: IconButton(
            tooltip: _visible ? 'Hide ${widget.label}' : 'Show ${widget.label}',
            icon: Icon(_visible ? Icons.visibility_off : Icons.visibility),
            onPressed: widget.enabled
                ? _toggle
                : null,
          ),
        ),
      );
}
