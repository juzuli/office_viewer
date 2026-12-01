import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

// Flutter 3.50 deprecates this import in favour of the separate material_ui
// package. Widgets built on material_ui do not work in apps that still use
// package:flutter/material.dart, so the package keeps this import; apps on
// material_ui use MaterialUiCompatibilityBridge (README, "Material apps").
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../api/cancellation.dart';
import '../../api/handle.dart';
import '../../api/parts.dart';
import '../../api/tiles.dart';
import '../../controller/document_controller.dart';
import '../../support/lru.dart';
import '../strings.dart';
import '../tiles/lod.dart';
import '../tiles/tile_key.dart';
import '../../support/image_debug.dart';

/// Renders and caches part thumbnails for [OfficeThumbnail]s, one service per
/// controller.
///
/// Thumbnails are rendered with `TilePriority.thumbnail` (the lowest class:
/// they never delay the tiles the reader is looking at) and, when they are
/// small enough, **share the viewer's base-image cache**, so a page whose
/// underlay is already cached shows instantly and a thumbnail that was
/// rendered also speeds up the viewer. Larger thumbnails are cached in a small
/// private LRU.
class ThumbnailService {
  ThumbnailService._(this.controller)
    : _private = ByteBudgetLru<TileKey, ui.Image>(
        maxBytes: 8 * 1024 * 1024,
        onEvict: (_, image) => image.dispose(),
      );

  static final Expando<ThumbnailService> _services = Expando();

  /// The service of [controller].
  static ThumbnailService of(OfficeDocumentController controller) =>
      _services[controller] ??= ThumbnailService._(controller);

  final OfficeDocumentController controller;
  final ByteBudgetLru<TileKey, ui.Image> _private;
  final Map<TileKey, Future<ui.Image?>> _pending = {};
  int _running = 0;
  final List<Completer<void>> _waiters = [];

  /// How many thumbnail renders may run at once.
  static const int maxConcurrent = 2;

  /// Renders started so far (tests).
  int rendersStarted = 0;

  /// The requests sent to the handle so far (tests): every one has
  /// `TilePriority.thumbnail`.
  final List<TileRequest> requests = [];

  /// A clone of the thumbnail image for [part] sized for [widthPx] device
  /// pixels, or null when it cannot be had. The caller owns (disposes) it.
  Future<ui.Image?> load(int part, double widthPx) async {
    final handle = controller.handle;
    final parts = controller.parts;
    if (handle == null || part < 0 || part >= parts.length) return null;
    final info = parts[part];
    final caches = controller.renderCaches;
    final docId = caches.docId;
    final baseScale = Lod.baseScaleFor(info.size);
    final wantScale = widthPx / math.max(1.0, info.size.width);
    final shared = baseScale != null && wantScale <= baseScale * 1.25;
    final bucket = (widthPx / 64).ceil();
    final key = shared
        ? TileKey.base(docId: docId, part: part, revision: info.revision)
        : TileKey(
            docId: docId,
            part: part,
            revision: info.revision,
            level: -2000,
            col: bucket,
            row: 0,
          );
    ui.Image? master = shared ? caches.thumbnails.peek(key) : _private.get(key);
    if (master != null && !imageDisposedInDebug(master)) {
      final copy = tryCloneImage(master);
      if (copy != null) return copy;
    }

    final pending = _pending[key] ??=
        _render(
          handle,
          info,
          key,
          shared: shared,
          widthPx: widthPx,
          baseScale: baseScale,
        ).whenComplete(() {
          _pending.remove(key);
        });
    master = await pending;
    if (master == null || imageDisposedInDebug(master)) return null;
    return tryCloneImage(master);
  }

  Future<void> _acquire() async {
    if (_running < maxConcurrent) {
      _running++;
      return;
    }
    final c = Completer<void>();
    _waiters.add(c);
    await c.future;
  }

  void _release() {
    if (_waiters.isNotEmpty) {
      _waiters.removeAt(0).complete();
    } else {
      _running--;
    }
  }

  Future<ui.Image?> _render(
    OfficeDocumentHandle handle,
    PartInfo info,
    TileKey key, {
    required bool shared,
    required double widthPx,
    required double? baseScale,
  }) async {
    await _acquire();
    try {
      if (handle.isClosed || !identical(handle, controller.handle)) return null;
      final size = info.size;
      Rect region = Offset.zero & size;
      double scale;
      if (shared) {
        scale = baseScale!;
      } else {
        // A part too large for one image shows its top-left corner.
        if (size.width > Lod.maxBaseSide || size.height > Lod.maxBaseSide) {
          region = Rect.fromLTWH(
            0,
            0,
            math.min(size.width, 1200),
            math.min(size.height, 1600),
          );
        }
        scale = math.min(4.0, widthPx / math.max(1.0, region.width));
      }
      final request = TileRequest(
        partIndex: key.part,
        region: region,
        scale: scale,
        partRevision: info.revision,
        priority: TilePriority.thumbnail,
        background: true,
      );
      rendersStarted++;
      requests.add(request);
      final RenderedTile tile;
      try {
        tile = await handle.renderTile(request);
      } on OperationCancelledException {
        return null;
      } catch (e, st) {
        debugPrint('office_viewer: thumbnail render failed: $e\n$st');
        return null;
      }
      ui.Image image;
      switch (tile) {
        case ImageTile(image: final i):
          image = i;
        case PixelTile():
          image = await tile.toImage();
          tile.dispose();
      }
      final caches = controller.renderCaches;
      if (handle.isClosed ||
          !identical(handle, controller.handle) ||
          caches.docId != key.docId) {
        image.dispose();
        return null;
      }
      if (shared) {
        caches.ledger.adopt(image);
        if (!caches.thumbnails.put(key, image)) {
          caches.ledger.release(image);
          return null;
        }
        return image;
      }
      final bytes = image.width * image.height * 4;
      if (!_private.put(key, image, bytes)) {
        // Too big to keep: hand a clone out and drop the master.
        final copy = image.clone();
        image.dispose();
        return copy;
      }
      return image;
    } finally {
      _release();
    }
  }
}

/// A thumbnail of one part (page, slide or sheet) of the controller's
/// document, [width] logical pixels wide.
///
/// It is rendered at the lowest priority, shares the viewer's base-image
/// cache and keeps its own handle on the image, so it stays valid when the
/// cache evicts. It rebuilds when the part's content changes (a DOCX page
/// whose `NUMPAGES` settled) and when the document changes.
class OfficeThumbnail extends StatefulWidget {
  const OfficeThumbnail({
    super.key,
    required this.controller,
    required this.part,
    required this.width,
    this.height,
    this.decoration,
    this.placeholder,
  });

  final OfficeDocumentController controller;
  final int part;

  /// Width in logical pixels; the height follows the part's aspect ratio
  /// unless [height] is given.
  final double width;
  final double? height;

  /// Paper decoration (colour, border, shadow). Default: white with a thin
  /// border.
  final BoxDecoration? decoration;

  /// Shown until the image arrives. Default: nothing (the paper shows).
  final WidgetBuilder? placeholder;

  @override
  State<OfficeThumbnail> createState() => _OfficeThumbnailState();
}

class _OfficeThumbnailState extends State<OfficeThumbnail> {
  ui.Image? _image;
  int _requestSeq = 0;
  int? _loadedRevision;
  int _loadedDoc = -1;
  double _dpr = 1;
  bool _started = false;

  OfficeDocumentController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _c.partsListenable.addListener(_onParts);
    _c.statusListenable.addListener(_onParts);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    if (!_started || dpr != _dpr) {
      _started = true;
      _dpr = dpr;
      _load();
    }
  }

  @override
  void didUpdateWidget(covariant OfficeThumbnail old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.partsListenable.removeListener(_onParts);
      old.controller.statusListenable.removeListener(_onParts);
      _c.partsListenable.addListener(_onParts);
      _c.statusListenable.addListener(_onParts);
      _replace(null);
    }
    if (old.part != widget.part ||
        old.controller != widget.controller ||
        old.width != widget.width) {
      _load();
    }
  }

  @override
  void dispose() {
    _requestSeq++;
    _c.partsListenable.removeListener(_onParts);
    _c.statusListenable.removeListener(_onParts);
    _image?.dispose();
    _image = null;
    super.dispose();
  }

  void _onParts() {
    if (!mounted) return;
    final parts = _c.parts;
    final docId = _c.renderCaches.docId;
    final revision = widget.part < parts.length
        ? parts[widget.part].revision
        : null;
    if (revision != _loadedRevision || docId != _loadedDoc) _load();
    setState(() {});
  }

  void _replace(ui.Image? next) {
    final old = _image;
    _image = next;
    old?.dispose();
  }

  Future<void> _load() async {
    final seq = ++_requestSeq;
    final parts = _c.parts;
    if (widget.part >= parts.length || _c.handle == null) {
      _replace(null);
      if (mounted) setState(() {});
      return;
    }
    _loadedRevision = parts[widget.part].revision;
    _loadedDoc = _c.renderCaches.docId;
    final image = await ThumbnailService.of(_c)
        .load(widget.part, widget.width * _dpr);
    if (!mounted || seq != _requestSeq) {
      image?.dispose();
      return;
    }
    _replace(image);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final parts = _c.parts;
    final info = widget.part < parts.length ? parts[widget.part] : null;
    final aspect = info == null || info.size.width <= 0
        ? 1.3
        : info.size.height / info.size.width;
    final height = widget.height ?? widget.width * aspect;
    final image = _image;
    final label = info == null
        ? null
        : const OfficeViewerStrings().partLabel(info);
    return Semantics(
      image: true,
      label: label,
      child: Container(
        width: widget.width,
        height: height,
        decoration:
            widget.decoration ??
            BoxDecoration(
              color: Colors.white,
              border: Border.all(color: const Color(0x33000000)),
            ),
        child: image == null || imageDisposedInDebug(image)
            ? widget.placeholder?.call(context)
            : RawImage(
                image: image,
                fit: BoxFit.fill,
                filterQuality: FilterQuality.medium,
              ),
      ),
    );
  }
}

/// A scrolling strip of [OfficeThumbnail]s for the controller's document,
/// with the current part marked; tapping one goes to that part.
///
/// Optional: use it as a side panel or a bottom bar. Vertical by default.
class OfficeThumbnailStrip extends StatefulWidget {
  const OfficeThumbnailStrip({
    super.key,
    required this.controller,
    this.thumbnailWidth = 96,
    this.axis = Axis.vertical,
    this.padding = const EdgeInsets.all(8),
    this.spacing = 8,
    this.selectedColor,
    this.onSelected,
  });

  final OfficeDocumentController controller;
  final double thumbnailWidth;
  final Axis axis;
  final EdgeInsets padding;
  final double spacing;

  /// The border colour of the current part. Default: the theme's primary.
  final Color? selectedColor;

  /// Called after a thumbnail was tapped and the controller navigated.
  final ValueChanged<int>? onSelected;

  @override
  State<OfficeThumbnailStrip> createState() => _OfficeThumbnailStripState();
}

class _OfficeThumbnailStripState extends State<OfficeThumbnailStrip> {
  final ScrollController _scroll = ScrollController();
  int _lastCurrent = -1;

  OfficeDocumentController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _c.currentPartListenable.addListener(_onCurrent);
  }

  @override
  void dispose() {
    _c.currentPartListenable.removeListener(_onCurrent);
    _scroll.dispose();
    super.dispose();
  }

  double get _extent {
    final parts = _c.parts;
    final w = widget.thumbnailWidth;
    final aspect = parts.isEmpty || parts.first.size.width <= 0
        ? 1.3
        : parts.first.size.height / parts.first.size.width;
    return (widget.axis == Axis.vertical ? w * aspect : w) + widget.spacing;
  }

  void _onCurrent() {
    final current = _c.currentPart;
    if (current == _lastCurrent || !_scroll.hasClients) return;
    _lastCurrent = current;
    final target = (current * _extent).clamp(
      0.0,
      _scroll.position.maxScrollExtent,
    );
    unawaited(
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final selected =
        widget.selectedColor ?? Theme.of(context).colorScheme.primary;
    return ListenableBuilder(
      listenable: Listenable.merge([
        _c.partsListenable,
        _c.currentPartListenable,
      ]),
      builder: (context, _) {
        final parts = _c.parts;
        final current = _c.currentPart;
        return ListView.separated(
          controller: _scroll,
          scrollDirection: widget.axis,
          padding: widget.padding,
          itemCount: parts.length,
          separatorBuilder: (_, _) => SizedBox(
            width: widget.axis == Axis.horizontal ? widget.spacing : 0,
            height: widget.axis == Axis.vertical ? widget.spacing : 0,
          ),
          itemBuilder: (context, i) {
            final isCurrent = i == current;
            return Center(
              child: GestureDetector(
                key: ValueKey('office-thumbnail-$i'),
                onTap: () {
                  _c.goToPart(i);
                  widget.onSelected?.call(i);
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    OfficeThumbnail(
                      controller: _c,
                      part: i,
                      width: widget.thumbnailWidth,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        border: Border.all(
                          color: isCurrent ? selected : const Color(0x33000000),
                          width: isCurrent ? 2 : 1,
                        ),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${i + 1}',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        fontWeight: isCurrent ? FontWeight.bold : null,
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }
}
