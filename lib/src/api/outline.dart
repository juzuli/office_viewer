import 'links.dart';

/// One entry of a document outline (table of contents).
final class OutlineNode {
  const OutlineNode({
    required this.title,
    this.target,
    this.children = const [],
  });

  final String title;

  /// Where the entry points; null for pure grouping nodes.
  final LinkTarget? target;

  final List<OutlineNode> children;

  /// This node and all descendants, depth first.
  Iterable<OutlineNode> flatten() sync* {
    yield this;
    for (final c in children) {
      yield* c.flatten();
    }
  }
}
