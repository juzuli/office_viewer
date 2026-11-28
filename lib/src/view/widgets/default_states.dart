import 'package:flutter/material.dart';

import '../../errors.dart';
import '../strings.dart';

/// The default "loading" content of `OfficeDocumentView`.
class OfficeLoadingView extends StatelessWidget {
  const OfficeLoadingView({
    super.key,
    this.strings = const OfficeViewerStrings(),
  });

  final OfficeViewerStrings strings;

  @override
  Widget build(BuildContext context) => Center(
    child: Semantics(
      label: strings.loading,
      child: const CircularProgressIndicator(),
    ),
  );
}

/// The default "failed" content of `OfficeDocumentView`: the error message
/// and, when [onRetry] is given, a "Try again" button.
class OfficeErrorView extends StatelessWidget {
  const OfficeErrorView({
    super.key,
    required this.error,
    this.onRetry,
    this.strings = const OfficeViewerStrings(),
  });

  final OfficeError error;
  final VoidCallback? onRetry;
  final OfficeViewerStrings strings;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(error.message, textAlign: TextAlign.center),
            if (onRetry != null) ...[
              const SizedBox(height: 12),
              TextButton(onPressed: onRetry, child: Text(strings.tryAgain)),
            ],
          ],
        ),
      ),
    );
  }
}
