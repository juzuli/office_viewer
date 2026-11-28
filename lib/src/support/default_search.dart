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
/// text fails to load, are skipped.
///
/// A document that is still gaining parts (`partsFinal == false`, e.g. a DOCX
/// being paginated) is searched **as the parts arrive**: the search runs from
/// [startPart] to the end of the document as it grows, waits for new parts
/// until the document is final, then wraps around to the parts before
/// [startPart]. The stream therefore ends only once every part was searched,
/// which for a progressive document means after `partsFinal`.
Stream<SearchHit> defaultSearch(
  OfficeDocumentHandle handle,
  SearchQuery query, {
  int startPart = 0,
  CancellationToken? cancel,
}) async* {
  if (query.text.isEmpty) return;
  final first = startPart < 0 ? 0 : startPart;
  final only = query.parts;

  Stream<SearchHit> searchPart(int index) async* {
    if (only != null && !only.contains(index)) return;
    final text = await _loadText(handle, index, cancel);
    if (text == null || text.text.isEmpty) return;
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

  // Forward from the start part, following a growing document.
  var index = first;
  while (true) {
    if (cancel?.isCancelled ?? false) return;
    if (handle.isClosed) return;
    if (index < handle.parts.length) {
      yield* searchPart(index);
      index++;
      continue;
    }
    if (handle.partsFinal) break;
    await _nextUpdate(handle, cancel);
  }
  // Wrap around to the parts before the start part.
  final end = first < handle.parts.length ? first : handle.parts.length;
  for (var i = 0; i < end; i++) {
    if (cancel?.isCancelled ?? false) return;
    if (handle.isClosed) return;
    yield* searchPart(i);
  }
}

/// Waits for the next parts update (or a short poll, in case the final update
/// was missed) so a growing document can be followed.
Future<void> _nextUpdate(
  OfficeDocumentHandle handle,
  CancellationToken? cancel,
) async {
  final done = Completer<void>();
  final sub = handle.partsUpdates.listen(
    (_) {
      if (!done.isCompleted) done.complete();
    },
    onError: (_) {
      if (!done.isCompleted) done.complete();
    },
    onDone: () {
      if (!done.isCompleted) done.complete();
    },
  );
  final timer = Timer(const Duration(milliseconds: 50), () {
    if (!done.isCompleted) done.complete();
  });
  try {
    await done.future;
    // Never spin on a handle whose update stream is silent or closed.
    await Future<void>.delayed(const Duration(milliseconds: 5));
  } finally {
    timer.cancel();
    await sub.cancel();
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
