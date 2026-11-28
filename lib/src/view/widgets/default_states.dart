import 'package:flutter/material.dart';

import '../../errors.dart';

/// The default "loading" content of `OfficeDocumentView`.
class OfficeLoadingView extends StatelessWidget {
  const OfficeLoadingView({super.key});

  @override
  Widget build(BuildContext context) =>
      const Center(child: CircularProgressIndicator());
}

/// The default "failed" content of `OfficeDocumentView`: the error message
/// and, when [onRetry] is given, a "Try again" button.
class OfficeErrorView extends StatelessWidget {
  const OfficeErrorView({super.key, required this.error, this.onRetry});

  final OfficeError error;
  final VoidCallback? onRetry;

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
              TextButton(onPressed: onRetry, child: const Text('Try again')),
            ],
          ],
        ),
      ),
    );
  }
}
