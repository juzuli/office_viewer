import 'dart:async';

import '../api/cancellation.dart';
import '../api/handle.dart';
import '../api/search.dart';
import '../api/text.dart';
import 'text_matcher.dart';

/// Searches a handle's text part by part, starting at [startPart] and
/// wrapping around. The default implementation of
/// `OfficeDocumentHandle.search`: engines with a faster index override it.
///
/// Hits stream in as parts are searched. Stops (without error) when [cancel]
/// fires or the subscription is cancelled. Parts that have no text, or whose
/// text fails to load, are skipped. A document that is still gaining parts
/// (`partsFinal == false`) is searched as far as it goes.
Stream<SearchHit> defaultSearch(
  OfficeDocumentHandle handle,
  SearchQuery query, {
  int startPart = 0,
  CancellationToken? cancel,
}) async* {
  if (query.text.isEmpty) return;
  final count = handle.parts.length;
  if (count == 0) return;
  final first = startPart.clamp(0, count - 1);
  for (var step = 0; step < count; step++) {
    if (cancel?.isCancelled ?? false) return;
    final index = (first + step) % count;
    final only = query.parts;
    if (only != null && !only.contains(index)) continue;
    if (handle.isClosed) return;
    final text = await _loadText(handle, index, cancel);
    if (text == null || text.text.isEmpty) continue;
    if (cancel?.isCancelled ?? false) return;
    final matcher = TextMatcher(text.text, caseSensitive: query.caseSensitive);
    for (final m in matcher.find(query.text, wholeWord: query.wholeWord)) {
      yield SearchHit(
        partIndex: index,
        start: m.start,
        end: m.end,
        rects: text.rectsForRange(m.start, m.end),
        context: _context(text.text, m.start, m.end),
      );
    }
  }
}

Future<PartText?> _loadText(
  OfficeDocumentHandle handle,
  int index,
  CancellationToken? cancel,
) async {
  try {
    return await handle.loadText(index, cancel: cancel);
  } on OperationCancelledException {
    return null;
  } catch (_) {
    return null;
  }
}

String _context(String text, int start, int end) {
  final from = start - 24 < 0 ? 0 : start - 24;
  final to = end + 24 > text.length ? text.length : end + 24;
  return text.substring(from, to).replaceAll(RegExp(r'\s+'), ' ').trim();
}
