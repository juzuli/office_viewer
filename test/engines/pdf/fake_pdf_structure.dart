import 'dart:async';
import 'dart:typed_data';
import 'dart:ui';

import 'package:office_viewer/office_viewer.dart';
import 'package:office_viewer/src/engines/pdf/pdf_structure.dart';

/// A scriptable [PdfStructureProvider]: the test decides what the "Dart
/// parse" answers and when.
class FakePdfStructureProvider extends PdfStructureProvider {
  FakePdfStructureProvider({
    this.structure,
    this.error,
    this.looksEncrypted = false,
    this.gate,
  });

  /// What the parse produces.
  final FakePdfStructure? structure;

  /// The error the parse fails with, instead.
  final Object? error;

  final bool looksEncrypted;

  /// When set, the parse completes only after this future does.
  final Future<void>? gate;

  FakeSession? session;
  String? passwordSeen;

  @override
  PdfStructureSession start(
    DocumentSource source, {
    Uint8List? bytes,
    String? path,
    String? password,
    OpenOptions options = const OpenOptions(),
  }) {
    passwordSeen = password;
    return session = FakeSession(this);
  }
}

class FakeSession extends PdfStructureSession {
  FakeSession(this.provider);
  final FakePdfStructureProvider provider;
  int discards = 0;

  @override
  Future<bool> get looksEncrypted async => provider.looksEncrypted;

  @override
  Future<PdfStructure> get structure async {
    await provider.gate;
    final e = provider.error;
    if (e != null) throw e;
    return provider.structure!;
  }

  @override
  Future<void> discard() async => discards++;
}

class FakePdfStructure extends PdfStructure {
  FakePdfStructure({
    this.sizes = const [Size(612, 792), Size(792, 612), Size(100, 200)],
    this.pageLabels = const ['i', 'ii', 'iii'],
    this.encrypted = false,
    this.repaired = false,
    this.copyAllowed = true,
    this.plain,
    this.rewriteError,
  });

  final List<Size> sizes;
  final List<String> pageLabels;
  final bool encrypted;
  final bool repaired;
  final bool copyAllowed;

  /// What [decryptedBytes] returns.
  final Uint8List? plain;
  final Object? rewriteError;

  bool disposed = false;
  int rewrites = 0;
  int trims = 0;

  @override
  Set<OfficeCapability> get capabilities => const {
    OfficeCapability.text,
    OfficeCapability.links,
    OfficeCapability.outline,
  };

  @override
  int get pageCount => sizes.length;

  @override
  List<Size> get pageSizes => sizes;

  @override
  List<String> get labels => pageLabels;

  @override
  bool get isEncrypted => encrypted;

  @override
  bool get wasRepaired => repaired;

  @override
  bool get canCopyText => copyAllowed;

  @override
  Future<Uint8List> decryptedBytes({
    CancellationToken cancel = CancellationToken.none,
  }) async {
    rewrites++;
    final e = rewriteError;
    if (e != null) throw e;
    return plain ?? Uint8List.fromList('%PDF-1.7 plain'.codeUnits);
  }

  @override
  Future<PartText?> loadText(int part, {CancellationToken? cancel}) async =>
      PartText(partIndex: part, text: 'page $part');

  @override
  Future<List<PartLink>> loadLinks(int part) async => [
    PartLink(
      partIndex: part,
      rects: const [Rect.fromLTWH(0, 0, 10, 10)],
      target: part == 0
          ? const PartTarget(1)
          : const PartTarget(99), // out of range for the renderer
    ),
    PartLink(
      partIndex: part,
      rects: const [Rect.fromLTWH(0, 0, 10, 10)],
      target: UriTarget(Uri.parse('https://example.com')),
    ),
  ];

  @override
  Future<List<OutlineNode>> loadOutline() async => const [
    OutlineNode(
      title: 'a',
      target: PartTarget(0),
      children: [OutlineNode(title: 'b', target: PartTarget(42))],
    ),
  ];

  @override
  Future<PartTarget?> resolveNamedTarget(String name) async =>
      name == 'x' ? const PartTarget(2) : const PartTarget(77);

  @override
  void trimMemory({bool aggressive = false}) => trims++;

  @override
  Future<void> dispose() async => disposed = true;
}
