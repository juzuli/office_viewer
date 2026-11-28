/// A caret position in a document: a part and a text offset within it.
final class DocumentTextPosition implements Comparable<DocumentTextPosition> {
  const DocumentTextPosition(this.part, this.offset);

  final int part;

  /// UTF-16 offset into `PartText.text` of [part].
  final int offset;

  @override
  int compareTo(DocumentTextPosition other) => part != other.part
      ? part.compareTo(other.part)
      : offset.compareTo(other.offset);

  @override
  bool operator ==(Object other) =>
      other is DocumentTextPosition &&
      other.part == part &&
      other.offset == offset;
  @override
  int get hashCode => Object.hash(part, offset);
  @override
  String toString() => 'DocumentTextPosition($part:$offset)';
}

/// A text selection that can span parts. The viewer uses its own model rather
/// than `SelectionArea`, which cannot cope with virtualised parts.
final class DocumentTextSelection {
  const DocumentTextSelection({required this.base, required this.extent});

  /// A collapsed selection (a caret).
  const DocumentTextSelection.collapsed(DocumentTextPosition position)
    : base = position,
      extent = position;

  /// Where the selection started (the anchor).
  final DocumentTextPosition base;

  /// Where it currently ends (the dragged edge); may precede [base].
  final DocumentTextPosition extent;

  bool get isCollapsed => base == extent;

  /// The earlier of [base] and [extent].
  DocumentTextPosition get start => base.compareTo(extent) <= 0 ? base : extent;

  /// The later of [base] and [extent].
  DocumentTextPosition get end => base.compareTo(extent) <= 0 ? extent : base;

  @override
  bool operator ==(Object other) =>
      other is DocumentTextSelection &&
      other.base == base &&
      other.extent == extent;
  @override
  int get hashCode => Object.hash(base, extent);
  @override
  String toString() => 'DocumentTextSelection($base -> $extent)';
}
