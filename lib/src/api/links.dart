import 'dart:ui';

/// Where a link points.
sealed class LinkTarget {
  const LinkTarget();
}

/// An external address. The viewer never opens it itself: the host decides.
final class UriTarget extends LinkTarget {
  const UriTarget(this.uri);
  final Uri uri;

  @override
  bool operator ==(Object other) => other is UriTarget && other.uri == uri;
  @override
  int get hashCode => uri.hashCode;
  @override
  String toString() => 'UriTarget($uri)';
}

/// A position inside the document.
final class PartTarget extends LinkTarget {
  const PartTarget(this.part, {this.position, this.zoomPercent});

  final int part;

  /// A point in part points to bring into view, if the link names one.
  final Offset? position;

  /// A zoom the link asks for, as a percentage, if any.
  final double? zoomPercent;

  @override
  bool operator ==(Object other) =>
      other is PartTarget &&
      other.part == part &&
      other.position == position &&
      other.zoomPercent == zoomPercent;
  @override
  int get hashCode => Object.hash(part, position, zoomPercent);
  @override
  String toString() => 'PartTarget($part)';
}

/// A named destination or bookmark, resolved by the engine on demand.
final class NamedTarget extends LinkTarget {
  const NamedTarget(this.name);
  final String name;

  @override
  bool operator ==(Object other) => other is NamedTarget && other.name == name;
  @override
  int get hashCode => name.hashCode;
  @override
  String toString() => 'NamedTarget($name)';
}

/// A clickable region of a part.
final class PartLink {
  const PartLink({
    required this.partIndex,
    required this.rects,
    required this.target,
    this.tooltip,
  });

  final int partIndex;

  /// Hit regions in part points.
  final List<Rect> rects;

  final LinkTarget target;

  final String? tooltip;
}
