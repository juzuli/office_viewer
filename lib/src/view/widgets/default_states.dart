// Flutter 3.50 deprecates this import in favour of the separate material_ui
// package. Widgets built on material_ui do not work in apps that still use
// package:flutter/material.dart, so the package keeps this import; apps on
// material_ui use MaterialUiCompatibilityBridge (README, "Material apps").
// ignore: deprecated_member_use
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
