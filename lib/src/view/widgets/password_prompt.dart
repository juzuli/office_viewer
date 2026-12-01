// Flutter 3.50 deprecates this import in favour of the separate material_ui
// package. Widgets built on material_ui do not work in apps that still use
// package:flutter/material.dart, so the package keeps this import; apps on
// material_ui use MaterialUiCompatibilityBridge (README, "Material apps").
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../controller/load_status.dart';
import '../strings.dart';

/// An inline password prompt: the default `passwordBuilder` of
/// `OfficeDocumentView`. Shows an error after a wrong password and disables
/// itself while the next attempt runs.
class OfficePasswordPrompt extends StatefulWidget {
  const OfficePasswordPrompt({
    super.key,
    required this.needed,
    required this.onUnlock,
    this.onCancel,
    this.strings = const OfficeViewerStrings(),
  });

  /// The status that asked for the password.
  final LoadPasswordNeeded needed;

  /// Called with the entered password; completes when the attempt is done.
  final Future<void> Function(String password) onUnlock;

  /// Called when the user gives up. When null no cancel button is shown.
  final VoidCallback? onCancel;

  /// The texts shown.
  final OfficeViewerStrings strings;

  @override
  State<OfficePasswordPrompt> createState() => _OfficePasswordPromptState();
}

class _OfficePasswordPromptState extends State<OfficePasswordPrompt> {
  final TextEditingController _field = TextEditingController();
  final FocusNode _focus = FocusNode();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _focusSoon();
  }

  @override
  void dispose() {
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// `TextField.autofocus` applies only when nothing in the scope has focus
  /// (the document view usually does), and the field drops focus while it is
  /// disabled for an attempt. Ask explicitly so the user can type at once.
  void _focusSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() => _busy = true);
    final password = _field.text;
    _field.clear();
    try {
      await widget.onUnlock(password);
    } finally {
      // Still here means the attempt failed: ready the field for another.
      if (mounted) {
        setState(() => _busy = false);
        _focusSoon();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final failed = widget.needed.previousAttemptFailed;
    // Its own Material: the TextField needs one, and the host may not have
    // one here (a material_ui app, see the README).
    return Material(
      type: MaterialType.transparency,
      child: Center(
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
                  widget.strings.passwordTitle,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _field,
                  focusNode: _focus,
                  obscureText: true,
                  autofocus: true,
                  enabled: !_busy,
                  decoration: InputDecoration(
                    labelText: widget.strings.passwordLabel,
                    border: const OutlineInputBorder(),
                    errorText: failed ? widget.strings.passwordWrong : null,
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
                        child: Text(widget.strings.cancel),
                      ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: _busy ? null : _submit,
                      child: Text(widget.strings.open),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
