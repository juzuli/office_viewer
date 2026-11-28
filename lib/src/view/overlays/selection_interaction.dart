import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, PointerDownEvent, kPrimaryButton, kSecondaryButton;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter/widgets.dart';

import '../../api/text.dart';
import '../../controller/document_controller.dart';
import '../../controller/selection.dart';
import '../viewport/gestures.dart';
import '../viewport/viewport_controller.dart';
import '../viewport/viewport_transform.dart';

enum _Granularity { character, word, paragraph }

enum _Drag { none, text, startHandle, endHandle }

/// The text-selection state machine of the viewer (our own model: Flutter's
/// `SelectionArea` cannot cope with virtualised parts).
///
/// * **Mouse**: press over text and drag to select; double-click selects a
///   word and dragging keeps extending by words; triple-click selects the
///   paragraph; right-click opens the toolbar.
/// * **Touch**: long-press selects a word, handles (see
///   `SelectionHandlesLayer`) drag either end, and the toolbar offers Copy
///   and Select all.
/// * The selection is a [DocumentTextSelection] on the controller; it can span
///   parts. Rectangles are drawn by the highlight layer through
///   `DocumentGeometry`.
///
/// The interaction also owns the loaded [PartText] of the visible parts (the
/// controller caches them too), which hit-testing needs synchronously.
class DocumentSelectionInteraction extends ChangeNotifier
    implements SelectionGestureSink {
  DocumentSelectionInteraction(this.viewport) {
    viewport.addListener(_onViewport);
    owner.selectionListenable.addListener(_onSelection);
    owner.statusListenable.addListener(_onDocument);
  }

  final ViewportController viewport;

  OfficeDocumentController get owner => viewport.owner;

  final Map<int, ({int revision, PartText text})> _texts = {};
  final Set<int> _loading = {};
  int _generation = 0;
  bool _disposed = false;

  _Drag _drag = _Drag.none;
  _Granularity _granularity = _Granularity.character;
  DocumentTextPosition? _anchor;
  TextRange? _anchorRange; // word / paragraph under the first press
  int _anchorPart = 0;
  Offset _grab = Offset.zero;

  DateTime _lastClick = DateTime.fromMillisecondsSinceEpoch(0);
  Offset _lastClickAt = Offset.zero;
  int _clicks = 0;

  bool _lastWasMouse = false;
  bool _touchSelection = false;
  bool _toolbarWanted = false;
  Offset? _toolbarPoint;

  /// Time within which consecutive clicks count as a double / triple click.
  static const Duration multiClickWindow = Duration(milliseconds: 400);

  /// Whether the last pointer that went down was a mouse.
  bool get lastPointerWasMouse => _lastWasMouse;

  /// True while a selection made by touch is shown with handles.
  bool get showHandles =>
      _touchSelection &&
      owner.selection != null &&
      !owner.selection!.isCollapsed;

  /// Whether the selection toolbar is requested (shown when the view is at
  /// rest).
  bool get toolbarWanted => _toolbarWanted;

  /// Where a mouse context menu was opened (viewport coordinates), or null.
  Offset? get toolbarPoint => _toolbarPoint;

  bool get enabled => viewport.options.selectionEnabled;

  @override
  bool get draggingHandle =>
      _drag == _Drag.startHandle || _drag == _Drag.endHandle;

  /// The loaded text of [part], or null while it loads (or has none).
  PartText? textOf(int part) {
    final e = _texts[part];
    if (e == null) return null;
    final parts = viewport.parts;
    final revision = part < parts.length ? parts[part].revision : e.revision;
    if (revision != e.revision) {
      _texts.remove(part);
      return null;
    }
    return e.text;
  }

  // --- loading ---------------------------------------------------------------

  void _onDocument() {
    _generation++;
    _texts.clear();
    _loading.clear();
    _drag = _Drag.none;
    _touchSelection = false;
    _toolbarWanted = false;
    _toolbarPoint = null;
  }

  void _onSelection() {
    if (owner.selection == null) {
      _touchSelection = false;
      _toolbarWanted = false;
      _toolbarPoint = null;
    }
    _ensureTexts();
    _notify();
  }

  void _onViewport() {
    _ensureTexts();
    _notify();
  }

  /// Loads the text of the visible parts: always the ones the selection
  /// touches, and the others once the view is at rest (a fling does not pay
  /// for text it will not use).
  void _ensureTexts() {
    if (_disposed || !enabled) return;
    final geo = viewport.geometry;
    final range = geo?.visibleParts();
    if (range == null) return;
    // Keep the text of the visible parts and a few around them only: a long
    // document scrolled end to end must not keep every page's text here (the
    // controller's own cache bounds the rest).
    if (_texts.length > 12) {
      _texts.removeWhere((k, _) => k < range.$1 - 4 || k > range.$2 + 4);
    }
    final sel = owner.selection;
    final idle = viewport.activity == ViewportActivity.idle;
    for (var i = range.$1; i <= range.$2; i++) {
      if (textOf(i) != null || _loading.contains(i)) continue;
      final inSelection =
          sel != null && i >= sel.start.part && i <= sel.end.part;
      if (!idle && !inSelection) continue;
      _load(i);
    }
  }

  void _load(int part) {
    if (!_loading.add(part)) return;
    final generation = _generation;
    final parts = viewport.parts;
    final revision = part < parts.length ? parts[part].revision : 0;
    unawaited(
      owner
          .loadPartText(part)
          .then((text) {
            _loading.remove(part);
            if (_disposed || generation != _generation || text == null) return;
            _texts[part] = (revision: revision, text: text);
            _notify();
          })
          .catchError((Object _) {
            _loading.remove(part);
          }),
    );
  }

  // --- hit testing -------------------------------------------------------------

  /// The caret position under [viewport] (viewport coordinates) or null.
  ///
  /// With [strict] only a point over a text fragment counts; otherwise the
  /// nearest text of the part under the point (or of the nearest visible part)
  /// is used, so a drag past the end of a line still extends the selection.
  DocumentTextPosition? positionAt(Offset point, {bool strict = false}) {
    final geo = viewport.geometry;
    if (geo == null) return null;
    var hit = geo.hitTest(point);
    if (hit == null) {
      if (strict) return null;
      final range = geo.visibleParts();
      if (range == null) return null;
      var best = -1;
      var bestD = double.infinity;
      for (var i = range.$1; i <= range.$2; i++) {
        final d = _distance(geo.partBounds(i), point);
        if (d < bestD) {
          bestD = d;
          best = i;
        }
      }
      if (best < 0) return null;
      hit = PartHit(best, geo.viewportToPart(best, point));
    }
    final text = textOf(hit.part);
    if (text == null || text.text.isEmpty) return null;
    if (strict && text.offsetAt(hit.position) == null) return null;
    return DocumentTextPosition(hit.part, _caret(text, hit.position));
  }

  /// Whether [point] is over selectable text (for the text cursor and for
  /// deciding that a mouse drag selects rather than pans).
  bool isOverText(Offset point) {
    if (!enabled) return false;
    final geo = viewport.geometry;
    final hit = geo?.hitTest(point);
    if (hit == null) return false;
    final text = textOf(hit.part);
    return text != null && text.offsetAt(hit.position) != null;
  }

  static double _distance(Rect r, Offset p) {
    final dx = p.dx < r.left
        ? r.left - p.dx
        : (p.dx > r.right ? p.dx - r.right : 0.0);
    final dy = p.dy < r.top
        ? r.top - p.dy
        : (p.dy > r.bottom ? p.dy - r.bottom : 0.0);
    return math.sqrt(dx * dx + dy * dy);
  }

  /// The caret offset at [point] (part points): before or after the character
  /// under it, depending on which half it is in.
  static int _caret(PartText text, Offset point) {
    final o = text.offsetAt(point, nearest: true);
    if (o == null) return 0;
    TextFragment? frag;
    for (final f in text.fragments) {
      if (o >= f.start && o < f.end) {
        frag = f;
        break;
      }
    }
    if (frag == null) return o;
    final box = frag.boxAt(o);
    final rtl = frag.direction == TextDirection.rtl;
    final after = rtl ? point.dx < box.center.dx : point.dx > box.center.dx;
    if (!after) return o;
    // Skip to the end of a grapheme cluster (units that share one box).
    var end = o;
    while (end + 1 < frag.end && frag.boxAt(end + 1) == box) {
      end++;
    }
    return end + 1;
  }

  // --- selection helpers ---------------------------------------------------------

  void _select(DocumentTextPosition base, DocumentTextPosition extent) {
    owner.setSelection(DocumentTextSelection(base: base, extent: extent));
  }

  TextRange _unitRange(PartText text, int offset, _Granularity g) {
    switch (g) {
      case _Granularity.character:
        return TextRange(start: offset, end: offset);
      case _Granularity.word:
        return text.wordAt(offset);
      case _Granularity.paragraph:
        return text.paragraphAt(offset);
    }
  }

  /// Extends from the press anchor to [pos], by the current granularity.
  void _extendTo(DocumentTextPosition pos) {
    final anchor = _anchor;
    if (anchor == null) return;
    if (_granularity == _Granularity.character) {
      _select(anchor, pos);
      return;
    }
    final range = _anchorRange;
    final text = textOf(pos.part);
    if (range == null || text == null) {
      _select(anchor, pos);
      return;
    }
    final unit = _unitRange(
      text,
      math.min(pos.offset, math.max(0, text.text.length - 1)),
      _granularity,
    );
    final anchorStart = DocumentTextPosition(_anchorPart, range.start);
    final anchorEnd = DocumentTextPosition(_anchorPart, range.end);
    if (pos.compareTo(anchorStart) < 0) {
      _select(anchorEnd, DocumentTextPosition(pos.part, unit.start));
    } else {
      _select(anchorStart, DocumentTextPosition(pos.part, unit.end));
    }
  }

  void _selectUnitAt(DocumentTextPosition pos, _Granularity g) {
    final text = textOf(pos.part);
    if (text == null || text.text.isEmpty) return;
    final o = math.min(pos.offset, text.text.length - 1);
    final unit = _unitRange(text, o, g);
    _granularity = g;
    _anchorPart = pos.part;
    _anchorRange = unit;
    _anchor = DocumentTextPosition(pos.part, unit.start);
    _select(
      DocumentTextPosition(pos.part, unit.start),
      DocumentTextPosition(pos.part, unit.end),
    );
  }

  // --- mouse -----------------------------------------------------------------------

  @override
  bool pointerDown(PointerDownEvent event) {
    _lastWasMouse = event.kind == PointerDeviceKind.mouse;
    if (!_lastWasMouse || !enabled) return false;
    _toolbarWanted = false;
    _toolbarPoint = null;
    if ((event.buttons & kSecondaryButton) != 0) {
      secondaryDown(event.localPosition);
      return false;
    }
    if ((event.buttons & kPrimaryButton) == 0) return false;
    _touchSelection = false;
    final now = DateTime.now();
    final near = (event.localPosition - _lastClickAt).distance < 8;
    _clicks = near && now.difference(_lastClick) < multiClickWindow
        ? math.min(3, _clicks + 1)
        : 1;
    _lastClick = now;
    _lastClickAt = event.localPosition;

    final pos = positionAt(event.localPosition, strict: true);
    if (pos == null) {
      // Over a gap or a blank area: a click clears; the drag pans.
      if (owner.selection != null) owner.clearSelection();
      _drag = _Drag.none;
      return false;
    }
    _drag = _Drag.text;
    switch (_clicks) {
      case 1:
        _granularity = _Granularity.character;
        _anchorRange = null;
        _anchorPart = pos.part;
        _anchor = pos;
        // A collapsed selection until the pointer moves.
        _select(pos, pos);
      case 2:
        _selectUnitAt(pos, _Granularity.word);
      default:
        _selectUnitAt(pos, _Granularity.paragraph);
    }
    return true;
  }

  @override
  bool suppressDoubleTapZoom(Offset position) =>
      _lastWasMouse && isOverText(position);

  @override
  void secondaryDown(Offset position) {
    if (!enabled) return;
    final pos = positionAt(position, strict: true);
    if (pos != null) {
      final sel = owner.selection;
      final inside =
          sel != null &&
          !sel.isCollapsed &&
          pos.compareTo(sel.start) >= 0 &&
          pos.compareTo(sel.end) <= 0;
      if (!inside) {
        _selectUnitAt(pos, _Granularity.word);
        _drag = _Drag.none;
      }
    }
    final sel = owner.selection;
    if (sel == null || sel.isCollapsed) return;
    _toolbarWanted = true;
    _toolbarPoint = position;
    _notify();
  }

  @override
  void dragStart(Offset position) {
    // The press already set the anchor; nothing to do until it moves.
  }

  @override
  void dragUpdate(Offset position) {
    _applyDrag(position);
    _autoScrollFor(position);
  }

  void _applyDrag(Offset position) {
    switch (_drag) {
      case _Drag.none:
        return;
      case _Drag.text:
        final pos = positionAt(position);
        if (pos != null) _extendTo(pos);
      case _Drag.startHandle:
      case _Drag.endHandle:
        _moveHandle(position);
    }
  }

  @override
  void dragEnd() => pointerUp();

  // --- autoscroll ------------------------------------------------------------

  Timer? _autoScroll;
  Offset? _lastPointer;

  /// Logical pixels from a viewport edge where a drag starts scrolling.
  static const double autoScrollEdge = 36;

  Offset _autoScrollDelta(Offset p) {
    final size = viewport.size;
    double axis(double v, double extent) {
      if (v < autoScrollEdge) {
        return -(autoScrollEdge - math.max(v, -autoScrollEdge)) / 3;
      }
      if (v > extent - autoScrollEdge) {
        return (math.min(v, extent + autoScrollEdge) -
                (extent - autoScrollEdge)) /
            3;
      }
      return 0;
    }

    return Offset(axis(p.dx, size.width), axis(p.dy, size.height));
  }

  /// While a drag is held near an edge, keep scrolling and extending the
  /// selection (the pointer need not move).
  void _autoScrollFor(Offset pointer) {
    _lastPointer = pointer;
    if (_drag == _Drag.none || _autoScrollDelta(pointer) == Offset.zero) {
      _stopAutoScroll();
      return;
    }
    _autoScroll ??= Timer.periodic(const Duration(milliseconds: 16), (_) {
      final p = _lastPointer;
      final delta = p == null ? Offset.zero : _autoScrollDelta(p);
      if (_disposed || _drag == _Drag.none || delta == Offset.zero) {
        _stopAutoScroll();
        return;
      }
      viewport.scrollBy(delta);
      _applyDrag(p!);
    });
  }

  void _stopAutoScroll() {
    _autoScroll?.cancel();
    _autoScroll = null;
  }

  @override
  void pointerUp() {
    _stopAutoScroll();
    final was = _drag;
    _drag = _Drag.none;
    if (was == _Drag.text) {
      final sel = owner.selection;
      // A click without a drag leaves nothing selected.
      if (_clicks == 1 && sel != null && sel.isCollapsed) {
        owner.clearSelection();
      }
    }
    if (was == _Drag.startHandle || was == _Drag.endHandle) {
      _toolbarWanted = true;
      _notify();
    } else if (was == _Drag.text && _touchSelection) {
      // The finger of a long press lifted: offer the toolbar.
      final sel = owner.selection;
      if (sel != null && !sel.isCollapsed) {
        _toolbarWanted = true;
        _notify();
      }
    }
  }

  // --- touch -----------------------------------------------------------------------

  @override
  void longPressStart(Offset position) {
    if (_lastWasMouse || !enabled) return;
    var pos = positionAt(position, strict: true);
    if (pos == null) {
      // Touch is imprecise: take the nearest text within a fingertip.
      final geo = viewport.geometry;
      final hit = geo?.hitTest(position);
      final text = hit == null ? null : textOf(hit.part);
      if (geo == null || hit == null || text == null) return;
      final o = text.offsetAt(hit.position, nearest: true);
      if (o == null) return;
      final frag = text.fragments.where((f) => o >= f.start && o < f.end);
      if (frag.isEmpty) return;
      final box = frag.first.bounds;
      final d = geo.partRectToViewport(hit.part, box);
      if (_distance(d, position) > 28) return;
      pos = DocumentTextPosition(hit.part, o);
    }
    _touchSelection = true;
    _drag = _Drag.text;
    _selectUnitAt(pos, _Granularity.word);
    _toolbarWanted = false;
    HapticFeedback.selectionClick();
    _notify();
  }

  @override
  void longPressMove(Offset position) {
    if (_drag != _Drag.text || !_touchSelection) return;
    final pos = positionAt(position);
    if (pos != null) _extendTo(pos);
    _autoScrollFor(position);
  }

  @override
  void longPressEnd() {
    if (_drag == _Drag.text && _touchSelection) {
      _drag = _Drag.none;
      _toolbarWanted = true;
      _notify();
    }
  }

  // --- handles ---------------------------------------------------------------------

  /// The box (part points) of the character at [offset] of [part], or of the
  /// last character when [offset] is at the end.
  Rect? charBox(int part, int offset) {
    final text = textOf(part);
    if (text == null || text.text.isEmpty) return null;
    final o = offset.clamp(0, text.text.length - 1);
    for (final f in text.fragments) {
      if (o >= f.start && o < f.end) return f.boxAt(o);
    }
    return null;
  }

  /// The start handle's anchor: bottom-left of the first selected character,
  /// in viewport coordinates, or null when it is not on a loaded part.
  Offset? startHandlePoint() {
    final sel = owner.selection;
    final geo = viewport.geometry;
    if (sel == null || sel.isCollapsed || geo == null) return null;
    final s = sel.start;
    final box = charBox(s.part, s.offset);
    if (box == null) return null;
    return geo.partToViewport(s.part, Offset(box.left, box.bottom));
  }

  /// The end handle's anchor: bottom-right of the last selected character.
  Offset? endHandlePoint() {
    final sel = owner.selection;
    final geo = viewport.geometry;
    if (sel == null || sel.isCollapsed || geo == null) return null;
    final e = sel.end;
    final box = charBox(e.part, e.offset - 1);
    if (box == null) return null;
    return geo.partToViewport(e.part, Offset(box.right, box.bottom));
  }

  /// A handle was grabbed at [pointer] (viewport coordinates).
  void handleDragStart({required bool start, required Offset pointer}) {
    final sel = owner.selection;
    if (sel == null || sel.isCollapsed) return;
    final anchor = start ? startHandlePoint() : endHandlePoint();
    _grab = anchor == null ? Offset.zero : pointer - anchor;
    _drag = start ? _Drag.startHandle : _Drag.endHandle;
    _toolbarWanted = false;
    _notify();
  }

  void handleDragUpdate(Offset pointer) {
    if (!draggingHandle) return;
    _moveHandle(pointer);
    _autoScrollFor(pointer);
  }

  void handleDragEnd() => pointerUp();

  void _moveHandle(Offset pointer) {
    final sel = owner.selection;
    if (sel == null) return;
    // Aim at the middle of the line above the fingertip.
    final aim = pointer - _grab + const Offset(0, -6);
    final pos = positionAt(aim);
    if (pos == null) return;
    final start = sel.start;
    final end = sel.end;
    if (_drag == _Drag.startHandle) {
      // Dragging past the other end swaps which handle is being dragged.
      if (pos.compareTo(end) >= 0) _drag = _Drag.endHandle;
      _select(end, pos);
    } else {
      if (pos.compareTo(start) <= 0) _drag = _Drag.startHandle;
      _select(start, pos);
    }
  }

  // --- toolbar ---------------------------------------------------------------------

  /// Hides the toolbar (after an action, or a tap elsewhere).
  void hideToolbar() {
    if (!_toolbarWanted && _toolbarPoint == null) return;
    _toolbarWanted = false;
    _toolbarPoint = null;
    _notify();
  }

  /// The rectangle (viewport coordinates) the toolbar is anchored to: the
  /// selection's first and last lines.
  ({Rect first, Rect last})? selectionAnchors() {
    final sel = owner.selection;
    final geo = viewport.geometry;
    if (sel == null || sel.isCollapsed || geo == null) return null;
    final s = sel.start;
    final e = sel.end;
    final a = charBox(s.part, s.offset);
    final b = charBox(e.part, e.offset - 1);
    if (a == null && b == null) return null;
    final first = a == null ? null : geo.partRectToViewport(s.part, a);
    final last = b == null ? null : geo.partRectToViewport(e.part, b);
    return (first: first ?? last!, last: last ?? first!);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _stopAutoScroll();
    viewport.removeListener(_onViewport);
    owner.selectionListenable.removeListener(_onSelection);
    owner.statusListenable.removeListener(_onDocument);
    super.dispose();
  }
}
