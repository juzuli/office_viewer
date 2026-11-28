import 'package:flutter/material.dart';

import '../../controller/load_status.dart';

/// An inline password prompt: the default `passwordBuilder` of
/// `OfficeDocumentView`. Shows an error after a wrong password and disables
/// itself while the next attempt runs.
class OfficePasswordPrompt extends StatefulWidget {
  const OfficePasswordPrompt({
    super.key,
    required this.needed,
    required this.onUnlock,
    this.onCancel,
  });

  /// The status that asked for the password.
  final LoadPasswordNeeded needed;

  /// Called with the entered password; completes when the attempt is done.
  final Future<void> Function(String password) onUnlock;

  /// Called when the user gives up. When null no cancel button is shown.
  final VoidCallback? onCancel;

  @override
  State<OfficePasswordPrompt> createState() => _OfficePasswordPromptState();
}

class _OfficePasswordPromptState extends State<OfficePasswordPrompt> {
  final TextEditingController _field = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() => _busy = true);
    final password = _field.text;
    _field.clear();
    try {
      await widget.onUnlock(password);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final failed = widget.needed.previousAttemptFailed;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Icon(
                Icons.lock_outline,
                size: 32,
                color: theme.colorScheme.primary,
              ),
              const SizedBox(height: 12),
              Text(
                'This document is password protected',
                textAlign: TextAlign.center,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _field,
                obscureText: true,
                autofocus: true,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: 'Password',
                  border: const OutlineInputBorder(),
                  errorText: failed
                      ? 'That password did not work. Try again.'
                      : null,
                ),
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (widget.onCancel != null)
                    TextButton(
                      onPressed: _busy ? null : widget.onCancel,
                      child: const Text('Cancel'),
                    ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: const Text('Open'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
