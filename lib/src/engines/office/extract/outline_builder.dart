import '../../../api/links.dart';
import '../../../api/outline.dart';

/// One heading before it is nested: its level (0 = top), title and target.
typedef FlatHeading = ({int level, String title, LinkTarget? target});

/// Nests [flat] headings into a tree by level. A heading attaches to the
/// nearest preceding heading with a lower level, so a document that skips a
/// level (an H1 followed by an H3) still comes out as a sensible tree.
List<OutlineNode> buildOutlineTree(List<FlatHeading> flat) {
  final roots = <_Draft>[];
  final stack = <_Draft>[];
  for (final h in flat) {
    final node = _Draft(h);
    while (stack.isNotEmpty && stack.last.heading.level >= h.level) {
      stack.removeLast();
    }
    if (stack.isEmpty) {
      roots.add(node);
    } else {
      stack.last.children.add(node);
    }
    stack.add(node);
  }
  return [for (final r in roots) r.build()];
}

class _Draft {
  _Draft(this.heading);

  final FlatHeading heading;
  final List<_Draft> children = [];

  OutlineNode build() => OutlineNode(
    title: heading.title,
    target: heading.target,
    children: [for (final c in children) c.build()],
  );
}
