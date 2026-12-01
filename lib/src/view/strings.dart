import 'package:flutter/foundation.dart';

import '../api/parts.dart';

/// Every user-visible string of the viewer, for localisation. The defaults
/// are English.
@immutable
class OfficeViewerStrings {
  const OfficeViewerStrings({
    this.loading = 'Loading',
    this.tryAgain = 'Try again',
    this.passwordTitle = 'This document is password protected',
    this.passwordLabel = 'Password',
    this.passwordWrong = 'That password did not work. Try again.',
    this.open = 'Open',
    this.cancel = 'Cancel',
    this.nextPartAction = 'Next page',
    this.previousPartAction = 'Previous page',
    this.zoomInAction = 'Zoom in',
    this.zoomOutAction = 'Zoom out',
    this.copy = 'Copy',
    this.selectAll = 'Select all',
    this.copied = 'Copied',
    this.search = 'Search',
    this.searchNoResults = 'No results',
    this.searchPrevious = 'Previous match',
    this.searchNext = 'Next match',
    this.searchClose = 'Close search',
    this.outline = 'Contents',
    this.outlineEmpty = 'This document has no contents list',
  });

  final String loading;
  final String tryAgain;
  final String passwordTitle;
  final String passwordLabel;
  final String passwordWrong;
  final String open;
  final String cancel;
  final String nextPartAction;
  final String previousPartAction;
  final String zoomInAction;
  final String zoomOutAction;

  /// The selection toolbar's actions.
  final String copy;
  final String selectAll;

  /// Feedback after a copy (for hosts that show a snackbar).
  final String copied;

  /// The optional search bar.
  final String search;
  final String searchNoResults;
  final String searchPrevious;
  final String searchNext;
  final String searchClose;

  /// The optional outline view.
  final String outline;
  final String outlineEmpty;

  /// "3 of 12" for the search bar.
  String searchCount(int current, int total) => '$current of $total';

  /// The label of the whole document for screen readers, e.g. "Document,
  /// page 3 of 12". [kind] is the kind of the current part.
  String documentLabel(PartKind kind, int current, int total) =>
      'Document, ${_kind(kind)} $current of $total';

  /// The label of one part, e.g. "Page 3" or the sheet name.
  String partLabel(PartInfo part) {
    final name = part.name;
    if (name != null && name.isNotEmpty) return name;
    final label = part.label;
    final n = label != null && label.isNotEmpty ? label : '${part.index + 1}';
    final kind = _kind(part.kind);
    return '${kind[0].toUpperCase()}${kind.substring(1)} $n';
  }

  String _kind(PartKind kind) => switch (kind) {
    PartKind.page => 'page',
    PartKind.sheet => 'sheet',
    PartKind.slide => 'slide',
  };
}
