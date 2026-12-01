import 'dart:math' as math;

// Flutter 3.50 deprecates this import in favour of the separate cupertino_ui
// package. It only supplies the iOS selection handles, which paint the same
// in any app; it moves together with the material import below.
// ignore: deprecated_member_use
import 'package:flutter/cupertino.dart' show cupertinoTextSelectionControls;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
// Flutter 3.50 deprecates this import in favour of the separate material_ui
// package. Widgets built on material_ui do not work in apps that still use
// package:flutter/material.dart, so the package keeps this import; apps on
// material_ui use MaterialUiCompatibilityBridge (README, "Material apps").
// ignore: deprecated_member_use
import 'package:flutter/material.dart'
    show AdaptiveTextSelectionToolbar, materialTextSelectionControls;
import 'package:flutter/widgets.dart';

import '../../controller/document_controller.dart';
import '../strings.dart';
import '../viewport/viewport_controller.dart';
import 'selection_interaction.dart';

/// Builds the handle for one end of a touch selection. [type] is
/// [TextSelectionHandleType.left] for the start and `right` for the end; the
/// handle's anchor (the point that sits on the text) comes from
/// [TextSelectionControls.getHandleAnchor].
typedef OfficeSelectionHandleBuilder = Widget Function(
  BuildContext context,
  TextSelectionHandleType type,
  double lineHeight,
);

/// The touch selection handles and the Copy / Select all toolbar, over the
/// document.
///
/// Handles are the platform's own (Material teardrops, Cupertino lollipops;
/// override with [handleBuilder] and [controls]); the toolbar is an
/// [AdaptiveTextSelectionToolbar], so it looks right on every platform and
/// for mouse context menus too.
class SelectionOverlayLayer extends StatefulWidget {
  const SelectionOverlayLayer({
    super.key,
    required this.viewport,
    required this.interaction,
    required this.strings,
    required this.onCopy,
    required this.onSelectAll,
    this.controls,
    this.handleBuilder,
  });

  final ViewportController viewport;
  final DocumentSelectionInteraction interaction;
  final OfficeViewerStrings strings;

  /// Copies the selection (the view puts it on the clipboard).
  final VoidCallback onCopy;
  final VoidCallback onSelectAll;

  /// Handle metrics and look. Null: Cupertino on iOS and macOS, else Material.
  final TextSelectionControls? controls;

  /// Replaces the handle drawing; sizes still come from [controls].
  final OfficeSelectionHandleBuilder? handleBuilder;

  @override
  State<SelectionOverlayLayer> createState() => _SelectionOverlayLayerState();
}

class _SelectionOverlayLayerState extends State<SelectionOverlayLayer> {
  OfficeDocumentController get _owner => widget.viewport.owner;

  TextSelectionControls get _controls =>
      widget.controls ??
      switch (defaultTargetPlatform) {
        TargetPlatform.iOS ||
        TargetPlatform.macOS => cupertinoTextSelectionControls,
        _ => materialTextSelectionControls,
      };

  Offset _toLocal(Offset global) {
    final box = context.findRenderObject();
    return box is RenderBox ? box.globalToLocal(global) : global;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.viewport,
        widget.interaction,
        _owner.selectionListenable,
        _owner.statusListenable,
      ]),
      builder: (context, _) {
        final sel = _owner.selection;
        if (sel == null || sel.isCollapsed || !widget.interaction.enabled) {
          return const SizedBox.shrink();
        }
        final children = <Widget>[];
        if (widget.interaction.showHandles) {
          children.addAll(_handles(context));
        }
        final toolbar = _toolbar(context);
        if (toolbar != null) children.add(toolbar);
        if (children.isEmpty) return const SizedBox.shrink();
        return Stack(clipBehavior: Clip.hardEdge, children: children);
      },
    );
  }

  // --- handles ---------------------------------------------------------------

  List<Widget> _handles(BuildContext context) {
    final interaction = widget.interaction;
    final geo = widget.viewport.geometry;
    if (geo == null) return const [];
    final out = <Widget>[];
    final view = Offset.zero & widget.viewport.size;
    for (final start in const [true, false]) {
      final point = start
          ? interaction.startHandlePoint()
          : interaction.endHandlePoint();
      if (point == null || !view.inflate(24).contains(point)) continue;
      final sel = _owner.selection!;
      final edge = start ? sel.start : sel.end;
      final box = interaction.charBox(edge.part, edge.offset - (start ? 0 : 1));
      final lineHeight = box == null
          ? 18.0
          : (geo.partRectToViewport(edge.part, box).height).clamp(10.0, 48.0);
      out.add(
        _handle(context, start: start, anchor: point, lineHeight: lineHeight),
      );
    }
    return out;
  }

  Widget _handle(
    BuildContext context, {
    required bool start,
    required Offset anchor,
    required double lineHeight,
  }) {
    final controls = _controls;
    final type = start
        ? TextSelectionHandleType.left
        : TextSelectionHandleType.right;
    final size = controls.getHandleSize(lineHeight);
    final handleAnchor = controls.getHandleAnchor(type, lineHeight);
    // A fingertip-sized hit area around the drawn handle.
    const pad = 14.0;
    final drawn =
        widget.handleBuilder?.call(context, type, lineHeight) ??
        controls.buildHandle(context, type, lineHeight);
    return Positioned(
      key: ValueKey(start ? 'office-handle-start' : 'office-handle-end'),
      left: anchor.dx - handleAnchor.dx - pad,
      top: anchor.dy - handleAnchor.dy - pad,
      width: size.width + pad * 2,
      height: size.height + pad * 2,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (e) => widget.interaction.handleDragStart(
          start: start,
          pointer: _toLocal(e.position),
        ),
        onPointerMove: (e) =>
            widget.interaction.handleDragUpdate(_toLocal(e.position)),
        onPointerUp: (_) => widget.interaction.handleDragEnd(),
        onPointerCancel: (_) => widget.interaction.handleDragEnd(),
        child: Padding(padding: const EdgeInsets.all(pad), child: drawn),
      ),
    );
  }

  // --- toolbar ---------------------------------------------------------------

  Widget? _toolbar(BuildContext context) {
    final interaction = widget.interaction;
    if (!interaction.toolbarWanted ||
        widget.viewport.activity != ViewportActivity.idle ||
        interaction.draggingHandle) {
      return null;
    }
    final strings = widget.strings;
    final items = <ContextMenuButtonItem>[
      if (_owner.canCopy)
        ContextMenuButtonItem(
          type: ContextMenuButtonType.copy,
          label: strings.copy,
          onPressed: () {
            interaction.hideToolbar();
            widget.onCopy();
          },
        ),
      ContextMenuButtonItem(
        type: ContextMenuButtonType.selectAll,
        label: strings.selectAll,
        onPressed: () {
          interaction.hideToolbar();
          widget.onSelectAll();
        },
      ),
    ];
    final size = widget.viewport.size;
    Offset primary;
    Offset secondary;
    final point = interaction.toolbarPoint;
    if (point != null) {
      primary = point;
      secondary = point;
    } else {
      final anchors = interaction.selectionAnchors();
      if (anchors == null) return null;
      final x = ((anchors.first.left + anchors.last.right) / 2)
          .clamp(24.0, math.max(24.0, size.width - 24))
          .toDouble();
      primary = Offset(x, anchors.first.top);
      secondary = Offset(x, anchors.last.bottom + 24);
    }
    if (!(Offset.zero & size).inflate(8).contains(primary)) return null;
    return AdaptiveTextSelectionToolbar.buttonItems(
      key: const ValueKey('office-selection-toolbar'),
      anchors: TextSelectionToolbarAnchors(
        primaryAnchor: primary,
        secondaryAnchor: secondary,
      ),
      buttonItems: items,
    );
  }
}
