import '../../../api/links.dart';

/// Turns the raw link string an Office IR stores into a [LinkTarget]:
///
/// * `#slide:N` jumps to slide index `N` (0-based): a [PartTarget];
/// * `#name` is a bookmark / named location: a [NamedTarget];
/// * anything else is an address: a [UriTarget] (the link layer decides which
///   schemes may reach the host).
///
/// Returns null for an empty or unparseable string.
LinkTarget? linkTargetFromRaw(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  if (s.startsWith('#slide:')) {
    final n = int.tryParse(s.substring(7));
    return n == null || n < 0 ? null : PartTarget(n);
  }
  if (s.startsWith('#')) {
    final name = s.substring(1);
    return name.isEmpty ? null : NamedTarget(name);
  }
  final uri = Uri.tryParse(s);
  if (uri == null) return null;
  return UriTarget(uri);
}
