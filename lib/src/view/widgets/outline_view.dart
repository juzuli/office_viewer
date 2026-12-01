// Flutter 3.50 deprecates this import in favour of the separate material_ui
// package. Widgets built on material_ui do not work in apps that still use
// package:flutter/material.dart, so the package keeps this import; apps on
// material_ui use MaterialUiCompatibilityBridge (README, "Material apps").
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../../api/outline.dart';
import '../../controller/document_controller.dart';
import '../strings.dart';

/// The document outline (table of contents) as an expandable list; tapping
/// an entry calls `controller.goToTarget`. Loads `controller.loadOutline()`
/// when the document opens (and again when a progressive document finishes).
///
/// Optional: hosts can build their own from `controller.loadOutline()`.
class OfficeOutlineView extends StatefulWidget {
  const OfficeOutlineView({
    super.key,
    required this.controller,
    this.onSelected,
    this.strings = const OfficeViewerStrings(),
    this.padding = EdgeInsets.zero,
  });

  final OfficeDocumentController controller;

  /// Called after an entry was followed (close a drawer here).
  final ValueChanged<OutlineNode>? onSelected;
  final OfficeViewerStrings strings;
  final EdgeInsetsGeometry padding;

  @override
  State<OfficeOutlineView> createState() => _OfficeOutlineViewState();
}

class _OfficeOutlineViewState extends State<OfficeOutlineView> {
  List<OutlineNode>? _nodes;
  int _seq = 0;

  OfficeDocumentController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    _c.statusListenable.addListener(_reload);
    _c.partsListenable.addListener(_onParts);
    _reload();
  }

  @override
  void didUpdateWidget(covariant OfficeOutlineView old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.statusListenable.removeListener(_reload);
      old.controller.partsListenable.removeListener(_onParts);
      _c.statusListenable.addListener(_reload);
      _c.partsListenable.addListener(_onParts);
      _reload();
    }
  }

  @override
  void dispose() {
    _seq++;
    _c.statusListenable.removeListener(_reload);
    _c.partsListenable.removeListener(_onParts);
    super.dispose();
  }

  // A progressive document's outline is final once its parts are.
  void _onParts() {
    if (_nodes != null && _nodes!.isEmpty && _c.partsFinal) _reload();
  }

  Future<void> _reload() async {
    final seq = ++_seq;
    if (_c.handle == null) {
      if (mounted) setState(() => _nodes = null);
      return;
    }
    final nodes = await _c.loadOutline();
    if (!mounted || seq != _seq) return;
    setState(() => _nodes = nodes);
  }

  @override
  Widget build(BuildContext context) {
    final nodes = _nodes;
    if (nodes == null) return const SizedBox.shrink();
    if (nodes.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(widget.strings.outlineEmpty, textAlign: TextAlign.center),
        ),
      );
    }
    // Its own Material: list tiles need one, and the host may not have one
    // here (a material_ui app, see the README).
    return Material(
      type: MaterialType.transparency,
      child: ListView(
        padding: widget.padding,
        children: [for (final n in nodes) _tile(context, n, 0)],
      ),
    );
  }

  Widget _tile(BuildContext context, OutlineNode node, int depth) {
    final follow = node.target == null
        ? null
        : () {
            _c.goToTarget(node.target!);
            widget.onSelected?.call(node);
          };
    final title = Text(
      node.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
    final indent = 16.0 + depth * 16;
    if (node.children.isEmpty) {
      return ListTile(
        key: ValueKey('office-outline-${node.title}'),
        dense: true,
        contentPadding: EdgeInsets.only(left: indent, right: 16),
        title: title,
        onTap: follow,
      );
    }
    return ExpansionTile(
      key: ValueKey('office-outline-${node.title}'),
      tilePadding: EdgeInsets.only(left: indent, right: 16),
      title: GestureDetector(onTap: follow, child: title),
      children: [for (final c in node.children) _tile(context, c, depth + 1)],
    );
  }
}
