import 'dart:async';

import 'dart:ui' show Offset;

import '../../../api/cancellation.dart';
import '../../../api/handle.dart';
import '../../../api/links.dart';
import '../../../api/outline.dart';
import '../../../api/parts.dart';
import '../../../api/tiles.dart';
import '../../../format.dart';
import '../extract/link_targets.dart';
import '../extract/outline_builder.dart';
import '../extract/text_extractor.dart';
import '../model/display_list.dart';
import '../ooxml/docx/docx_model.dart';
import '../ooxml/docx/docx_paginator.dart';
import '../paint/prepared_part.dart';
import '../paint/ui_scheduler.dart';
import 'handle_base.dart';

/// A DOCX (or legacy DOC) document, paginated **progressively** on the UI isolate.
///
/// [start] runs the paginator in 4 ms slices through `scheduleTask`, so a
/// 5 MB document never blocks a frame. Pages are published to [parts] and
/// [partsUpdates] as they become final (the first one after the first slice
/// that completes a page); the last update is final and carries the pages
/// whose `NUMPAGES` text changed (their `revision` is bumped).
class DocxHandle extends OfficeSuiteHandle {
  DocxHandle({
    required super.zip,
    required super.limits,
    required super.fonts,
    super.warnings,
    required DocxDocument document,
    super.format = OfficeFormat.docx,
    super.renderer,
  }) : paginator = DocxPaginator(document, fonts);

  final DocxPaginator paginator;

  List<PartInfo> _parts = const [];
  bool _final = false;
  final StreamController<PartsUpdate> _updates =
      StreamController<PartsUpdate>.broadcast();
  final Completer<void> _firstParts = Completer<void>();
  Future<void>? _running;
  DateTime _lastPublish = DateTime.fromMillisecondsSinceEpoch(0);

  /// Length of each slice (the plan's 4 ms budget).
  Duration sliceBudget = UiScheduler.sliceBudget;

  /// Minimum time between non-final updates (keeps the viewer from
  /// re-laying out on every page).
  Duration publishInterval = const Duration(milliseconds: 50);

  @override
  Set<OfficeCapability> get capabilities => const {
    OfficeCapability.cancellation,
    OfficeCapability.progressiveParts,
    OfficeCapability.text,
    OfficeCapability.links,
    OfficeCapability.outline,
  };

  @override
  Future<ExtractedPart?> extractPart(int index) {
    // Only final pages are extracted; the page still filling is not a part.
    if (index < 0 || index >= paginator.pages.length) {
      return Future.value(null);
    }
    final page = paginator.pages[index];
    return DisplayListExtractor.extract(
      partIndex: index,
      // A snapshot: the finalize pass may patch ops (NUMPAGES) meanwhile.
      display: DisplayList(ops: List.of(page.ops), size: page.size),
      fonts: fonts,
      sortByTop: true,
    );
  }

  @override
  LinkTarget? resolveLink(String raw, int index) {
    if (raw.startsWith('#') && !raw.startsWith('#slide:')) {
      final name = raw.substring(1);
      final anchor = paginator.anchors[name];
      if (anchor != null && anchor.page < parts.length) {
        return PartTarget(anchor.page, position: Offset(0, anchor.y));
      }
      // Not paginated that far yet: resolved on demand.
      return name.isEmpty ? null : NamedTarget(name);
    }
    return linkTargetFromRaw(raw);
  }

  @override
  Future<PartTarget?> resolveNamedTarget(String name) async {
    // A bookmark may sit on a page that is not paginated yet.
    await whenFinal;
    if (isClosed) return null;
    final anchor = paginator.anchors[name];
    if (anchor == null || anchor.page >= parts.length) return null;
    return PartTarget(anchor.page, position: Offset(0, anchor.y));
  }

  @override
  Future<List<OutlineNode>> loadOutline() async {
    await whenFinal;
    if (isClosed) return const [];
    return buildOutlineTree([
      for (final h in paginator.headings)
        if (h.page < parts.length)
          (
            level: h.level,
            title: h.title,
            target: PartTarget(h.page, position: Offset(0, h.y)),
          ),
    ]);
  }

  @override
  List<PartInfo> get parts => _parts;

  @override
  bool get partsFinal => _final;

  @override
  int? get estimatedPartCount =>
      _final ? _parts.length : paginator.estimatedPageCount;

  @override
  Stream<PartsUpdate> get partsUpdates => _updates.stream;

  /// Completes when at least one page is published (or the body is done).
  Future<void> get firstPartsReady => _firstParts.future;

  /// Completes when pagination (and `NUMPAGES` finalisation) is complete.
  Future<void> get whenFinal => _running ?? Future<void>.value();

  /// Starts paginating (idempotent).
  void start() => _running ??= _run();

  Future<void> _run() async {
    try {
      while (!isClosed && !paginator.isDone) {
        await UiScheduler.run(
          () => paginator.step(budget: sliceBudget),
          label: 'docx.paginate',
        );
        _publish(final_: false);
        // Let frames and input run between slices.
        await Future<void>.delayed(Duration.zero);
      }
      if (isClosed) return;
      final changed = paginator.finalize();
      _publish(final_: true, patched: changed);
    } catch (_) {
      // A pagination failure ends the document at the pages so far.
      if (!isClosed) _publish(final_: true);
    } finally {
      if (!_firstParts.isCompleted) _firstParts.complete();
    }
  }

  PartInfo _info(int i) {
    final page = paginator.pages[i];
    return PartInfo(
      index: i,
      kind: PartKind.page,
      size: page.size,
      name: 'Page ${i + 1}',
      revision: page.revision,
    );
  }

  void _publish({required bool final_, Set<int> patched = const {}}) {
    final now = DateTime.now();
    if (!final_) {
      if (!paginator.hasNewPages) return;
      // Throttle: pages stay queued in the paginator until the next slice.
      if (_parts.isNotEmpty && now.difference(_lastPublish) < publishInterval) {
        return;
      }
    }
    final fresh = paginator.takeNewPages();
    final changed = <int>{};
    final next = List<PartInfo>.of(_parts);
    for (final page in fresh) {
      next.add(_info(page.index));
      changed.add(page.index);
    }
    for (final i in patched) {
      if (i < next.length) {
        next[i] = _info(i);
        changed.add(i);
        preparedParts.remove(i); // its content changed
        invalidateExtracted(i);
      }
    }
    if (final_ && paginator.pages.length > next.length) {
      for (var i = next.length; i < paginator.pages.length; i++) {
        next.add(_info(i));
        changed.add(i);
      }
    }
    _parts = List.unmodifiable(next);
    _lastPublish = now;
    if (final_) _final = true;
    if (!_firstParts.isCompleted && _parts.isNotEmpty) _firstParts.complete();
    if (!_updates.isClosed) {
      _updates.add(
        PartsUpdate(parts: _parts, isFinal: final_, changed: changed),
      );
    }
  }

  @override
  Future<ImageTile> renderPart(
    TileRequest request,
    CancellationToken? cancel,
  ) async {
    final index = request.partIndex;
    final page = paginator.pages[index];
    final prepared = preparedParts.obtain(
      index,
      () => PreparedPart(page.display, fonts),
    );
    try {
      return await renderer.renderDisplayList(
        prepared: prepared,
        region: request.region,
        scale: request.scale,
        images: images,
        cancel: cancel,
      );
    } finally {
      preparedParts.recharge();
    }
  }

  @override
  void onClosing() {
    // Stop at the next slice.
  }

  @override
  void disposeContent() {
    if (!_updates.isClosed) _updates.close();
  }
}
