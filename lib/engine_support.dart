/// Helpers for authors of custom [OfficeEngine]s.
///
/// Engines never touch `dart:io` or switch on `DocumentSource`: read the
/// source with [readSourceBytes] / [readSourceHead], run heavy parsing with
/// [runOffUiIsolate], cache with [ByteBudgetLru] and search with
/// [TextMatcher]. This library is advanced and optional; hosts that only view
/// documents import `package:office_viewer/office_viewer.dart`.
library;

export 'src/io/source_reader.dart' show readSourceBytes, readSourceHead;
export 'src/support/default_search.dart' show defaultSearch;
export 'src/support/isolate_runner.dart' show runOffUiIsolate;
export 'src/support/lru.dart' show ByteBudgetLru;
export 'src/support/text_matcher.dart' show TextMatch, TextMatcher;
export 'src/viewer_limits.dart' show clipTileRegionToPart;
