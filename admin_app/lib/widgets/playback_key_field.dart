import 'package:flutter/material.dart';

class PlaybackKeyField extends StatefulWidget {
  const PlaybackKeyField({
    super.key,
    required this.controller,
    required this.label,
    this.enabled = true,
  });

  final TextEditingController controller;
  final String label;
  final bool enabled;

  @override
  State<PlaybackKeyField> createState() => _PlaybackKeyFieldState();
}

class _PlaybackKeyFieldState extends State<PlaybackKeyField> {
  bool _visible = false;

  @override
  Widget build(BuildContext context) => TextField(
        controller: widget.controller,
        enabled: widget.enabled,
        obscureText: !_visible || !widget.enabled,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          labelText: widget.label,
          suffixIcon: IconButton(
            tooltip: _visible ? 'Hide ${widget.label}' : 'Show ${widget.label}',
            icon: Icon(_visible ? Icons.visibility_off : Icons.visibility),
            onPressed: widget.enabled
                ? () => setState(() => _visible = !_visible)
                : null,
          ),
        ),
      );
}
