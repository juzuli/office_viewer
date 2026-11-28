import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter/painting.dart';

/// How each part (page, slide, sheet) is drawn on the canvas behind its
/// content: paper colour, shadow, border and spacing.
///
/// [gap] and [padding] are in **points** (1/72 in) so the layout does not
/// change while zooming; shadows and borders are in logical pixels.
@immutable
class OfficePartDecoration {
  const OfficePartDecoration({
    this.pageColor = const Color(0xFFFFFFFF),
    this.shadow = const [
      BoxShadow(color: Color(0x33000000), blurRadius: 6, offset: Offset(0, 1)),
    ],
    this.border,
    this.gap = 12,
    this.padding = 12,
  }) : assert(gap >= 0),
       assert(padding >= 0);

  /// The colour behind the rendered content.
  final Color pageColor;

  /// Shadows drawn around each part.
  final List<BoxShadow> shadow;

  /// An optional outline.
  final BorderSide? border;

  /// Space between consecutive parts, in points.
  final double gap;

  /// Space around the strip (and around a single part), in points.
  final double padding;

  /// No shadow, border or spacing: the content fills the viewport.
  static const OfficePartDecoration none = OfficePartDecoration(
    shadow: [],
    gap: 0,
    padding: 0,
  );

  OfficePartDecoration copyWith({
    Color? pageColor,
    List<BoxShadow>? shadow,
    BorderSide? border,
    double? gap,
    double? padding,
  }) => OfficePartDecoration(
    pageColor: pageColor ?? this.pageColor,
    shadow: shadow ?? this.shadow,
    border: border ?? this.border,
    gap: gap ?? this.gap,
    padding: padding ?? this.padding,
  );

  @override
  bool operator ==(Object other) =>
      other is OfficePartDecoration &&
      other.pageColor == pageColor &&
      _listEq(other.shadow, shadow) &&
      other.border == border &&
      other.gap == gap &&
      other.padding == padding;

  @override
  int get hashCode =>
      Object.hash(pageColor, Object.hashAll(shadow), border, gap, padding);
}

bool _listEq(List<BoxShadow> a, List<BoxShadow> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
