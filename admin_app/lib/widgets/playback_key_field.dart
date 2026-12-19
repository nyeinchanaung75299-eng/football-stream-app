import 'package:flutter/material.dart';

class PlaybackKeyField extends StatefulWidget {
  const PlaybackKeyField({
    super.key,
    required this.controller,
    required this.label,
    this.enabled = true,
    this.validator,
    this.errorText,
  });

  final TextEditingController controller;
  final String label;
  final bool enabled;
  final String? Function(String?)? validator;
  final String? errorText;

  @override
  State<PlaybackKeyField> createState() => _PlaybackKeyFieldState();
}

class _PlaybackKeyFieldState extends State<PlaybackKeyField> {
  bool _visible = false;

  @override
  Widget build(BuildContext context) => TextFormField(
        controller: widget.controller,
        enabled: widget.enabled,
        validator: widget.validator,
        obscureText: !_visible || !widget.enabled,
        autocorrect: false,
        enableSuggestions: false,
        decoration: InputDecoration(
          labelText: widget.label,
          errorText: widget.errorText,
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
