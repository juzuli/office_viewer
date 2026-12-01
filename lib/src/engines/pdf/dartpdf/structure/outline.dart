import '../../../../api/links.dart';
import '../../../../api/outline.dart';
import '../file.dart';
import '../objects.dart';
import 'names.dart';

const int _maxOutlineNodes = 100000;

/// Reads `/Outlines` into [OutlineNode]s. Iterative, cycle-safe and bounded.
List<OutlineNode> readOutline(PdfFile file, Destinations dests) {
  final root = file.dictOf(file.catalog['Outlines']);
  if (root == null) return const [];
  final seen = <int>{};
  var count = 0;

  // Frame: the item currently being iterated and where to put the results.
  final top = _Frame(root['First'], null);
  final stack = <_Frame>[top];
  while (stack.isNotEmpty) {
    final f = stack.last;
    final ref = f.next;
    if (ref == null) {
      stack.removeLast();
      if (stack.isNotEmpty) {
        final parent = stack.last;
        parent.pending!.children.addAll(f.out);
      }
      continue;
    }
    final d = file.dictOf(ref);
    if (d == null ||
        (ref is PdfRef && !seen.add(ref.num)) ||
        ++count > _maxOutlineNodes) {
      f.next = null;
      continue;
    }
    f.next = d['Next'];
    final node = _Draft(file.textOf(d['Title']) ?? '', _target(file, dests, d));
    f.out.add(node);
    if (d['First'] != null && stack.length < file.limits.maxNesting) {
      f.pending = node;
      stack.add(_Frame(d['First'], null));
      // Children are appended into [node] when the child frame finishes.
      stack.last.out = <_Draft>[];
    }
  }
  return top.out.map((d) => d.build()).toList();
}

LinkTarget? _target(PdfFile file, Destinations dests, PdfDict d) {
  if (d['Dest'] != null) return dests.resolveDest(d['Dest']);
  if (d['A'] != null) return dests.resolveAction(d['A']);
  return null;
}

final class _Draft {
  _Draft(this.title, this.target);
  final String title;
  final LinkTarget? target;
  final List<_Draft> children = [];

  OutlineNode build() => OutlineNode(
    title: title,
    target: target,
    children: [for (final c in children) c.build()],
  );
}

final class _Frame {
  _Frame(this.next, this.pending);
  PdfObject? next;
  _Draft? pending;
  List<_Draft> out = [];
}
