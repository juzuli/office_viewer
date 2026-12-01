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

  Map<String, Object?> toJson() => {'part': part, 'offset': offset};

  /// Reads the output of [toJson]; null when it is malformed.
  static DocumentTextPosition? fromJson(Object? json) {
    if (json is! Map) return null;
    final part = json['part'];
    final offset = json['offset'];
    if (part is! int || offset is! int || part < 0 || offset < 0) return null;
    return DocumentTextPosition(part, offset);
  }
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

  Map<String, Object?> toJson() => {
    'base': base.toJson(),
    'extent': extent.toJson(),
  };

  /// Reads the output of [toJson]; null when it is malformed.
  static DocumentTextSelection? fromJson(Object? json) {
    if (json is! Map) return null;
    final base = DocumentTextPosition.fromJson(json['base']);
    final extent = DocumentTextPosition.fromJson(json['extent']);
    if (base == null || extent == null) return null;
    return DocumentTextSelection(base: base, extent: extent);
  }
}
