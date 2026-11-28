import 'dart:typed_data';

/// A document format the library knows by name. Whether it can be opened
/// depends on which engines are registered (see `OfficeEngineRegistry`).
enum OfficeFormat {
  pdf(['pdf'], ['application/pdf']),
  docx(
    ['docx'],
    ['application/vnd.openxmlformats-officedocument.wordprocessingml.document'],
  ),
  xlsx(
    ['xlsx'],
    ['application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'],
  ),
  pptx(
    ['pptx'],
    [
      'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    ],
  ),
  doc(['doc'], ['application/msword']),
  xls(['xls'], ['application/vnd.ms-excel']),
  ppt(['ppt'], ['application/vnd.ms-powerpoint']),
  odt(['odt'], ['application/vnd.oasis.opendocument.text']),
  ods(['ods'], ['application/vnd.oasis.opendocument.spreadsheet']),
  odp(['odp'], ['application/vnd.oasis.opendocument.presentation']),
  csv(['csv', 'tsv'], ['text/csv', 'text/tab-separated-values']),
  txt(['txt', 'text', 'log'], ['text/plain']),
  unknown([], []);

  const OfficeFormat(this.extensions, this.mimeTypes);

  /// Lower-case file extensions without the dot, e.g. `['csv', 'tsv']`.
  final List<String> extensions;

  /// MIME types for this format.
  final List<String> mimeTypes;

  /// The format for a file name such as `report.DOCX`, by extension only.
  /// Returns [unknown] for names without a known extension.
  static OfficeFormat fromName(String? name) {
    if (name == null) return unknown;
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) return unknown;
    return fromExtension(name.substring(dot + 1));
  }

  /// The format for a bare extension (`docx`, `.docx` and `DOCX` all work).
  static OfficeFormat fromExtension(String? extension) {
    if (extension == null) return unknown;
    var e = extension.toLowerCase();
    if (e.startsWith('.')) e = e.substring(1);
    for (final f in values) {
      if (f.extensions.contains(e)) return f;
    }
    return unknown;
  }

  /// The format for a MIME type, ignoring parameters (`text/csv; charset=x`).
  static OfficeFormat fromMimeType(String? mimeType) {
    if (mimeType == null) return unknown;
    final m = mimeType.split(';').first.trim().toLowerCase();
    for (final f in values) {
      if (f.mimeTypes.contains(m)) return f;
    }
    return unknown;
  }
}

/// The container a document's bytes are wrapped in, judged from magic bytes.
enum ContainerKind {
  /// Starts with `%PDF` (within the first 1 KB).
  pdf,

  /// A zip: OOXML or ODF.
  zip,

  /// A Compound File Binary (OLE2): legacy Office or encrypted OOXML.
  cfb,

  /// No binary signature; plain text (CSV, TXT).
  text,

  /// Too short or unrecognisable.
  unknown,
}

/// The outcome of [FormatDetection.detect].
final class FormatDetection {
  const FormatDetection({
    required this.format,
    required this.container,
    this.declared = OfficeFormat.unknown,
  });

  /// The best guess at what the document is. Content wins over the name.
  final OfficeFormat format;

  /// What the leading bytes say the container is.
  final ContainerKind container;

  /// What the file name or MIME type claimed, before looking at the content.
  final OfficeFormat declared;

  /// True when the name/MIME claimed one format and the content said another.
  bool get extensionMismatch =>
      declared != OfficeFormat.unknown && declared != format;

  /// Bytes of a document's head that [detect] needs for every rule.
  static const int headBytes = 4096;

  /// Decides the format from the first bytes ([head]) and the name/MIME hints.
  ///
  /// * `%PDF` within the first 1 KB is a PDF whatever the name says.
  /// * A zip whose first entry is `mimetype` is ODF (type from its content,
  ///   else the extension).
  /// * Any other zip is OOXML: by extension, else by the part names visible in
  ///   [head] (`word/`, `xl/`, `ppt/`).
  /// * A CFB container is judged by extension: `doc`/`xls`/`ppt` are legacy
  ///   files, `docx`/`xlsx`/`pptx` are encrypted OOXML.
  /// * Anything else with a text extension is csv/tsv/txt.
  static FormatDetection detect({
    Uint8List? head,
    String? fileName,
    String? mimeType,
  }) {
    var declared = OfficeFormat.fromName(fileName);
    if (declared == OfficeFormat.unknown) {
      declared = OfficeFormat.fromMimeType(mimeType);
    }
    if (head == null || head.isEmpty) {
      return FormatDetection(
        format: declared,
        container: ContainerKind.unknown,
        declared: declared,
      );
    }

    if (_hasPdfMagic(head)) {
      return FormatDetection(
        format: OfficeFormat.pdf,
        container: ContainerKind.pdf,
        declared: declared,
      );
    }

    if (_isZip(head)) {
      return FormatDetection(
        format: _zipFormat(head, declared),
        container: ContainerKind.zip,
        declared: declared,
      );
    }

    if (_isCfb(head)) {
      final f = switch (declared) {
        OfficeFormat.doc ||
        OfficeFormat.xls ||
        OfficeFormat.ppt ||
        OfficeFormat.docx ||
        OfficeFormat.xlsx ||
        OfficeFormat.pptx => declared,
        _ => OfficeFormat.unknown,
      };
      return FormatDetection(
        format: f,
        container: ContainerKind.cfb,
        declared: declared,
      );
    }

    final isText = declared == OfficeFormat.csv || declared == OfficeFormat.txt;
    return FormatDetection(
      format: isText ? declared : OfficeFormat.unknown,
      container: _looksLikeText(head)
          ? ContainerKind.text
          : ContainerKind.unknown,
      declared: declared,
    );
  }

  static bool _hasPdfMagic(Uint8List h) {
    final limit = (h.length < 1024 ? h.length : 1024) - 4;
    for (var i = 0; i <= limit; i++) {
      if (h[i] == 0x25 &&
          h[i + 1] == 0x50 &&
          h[i + 2] == 0x44 &&
          h[i + 3] == 0x46) {
        return true;
      }
    }
    return false;
  }

  static bool _isZip(Uint8List h) =>
      h.length >= 4 &&
      h[0] == 0x50 &&
      h[1] == 0x4B &&
      ((h[2] == 0x03 && h[3] == 0x04) ||
          (h[2] == 0x05 && h[3] == 0x06) ||
          (h[2] == 0x07 && h[3] == 0x08));

  static bool _isCfb(Uint8List h) =>
      h.length >= 8 &&
      h[0] == 0xD0 &&
      h[1] == 0xCF &&
      h[2] == 0x11 &&
      h[3] == 0xE0 &&
      h[4] == 0xA1 &&
      h[5] == 0xB1 &&
      h[6] == 0x1A &&
      h[7] == 0xE1;

  static OfficeFormat _zipFormat(Uint8List h, OfficeFormat declared) {
    // ODF: first local entry is a stored `mimetype` file.
    final odf = _odfFormat(h);
    if (odf != null) {
      if (odf != OfficeFormat.unknown) return odf;
      return switch (declared) {
        OfficeFormat.odt || OfficeFormat.ods || OfficeFormat.odp => declared,
        _ => OfficeFormat.unknown,
      };
    }
    if (declared == OfficeFormat.docx ||
        declared == OfficeFormat.xlsx ||
        declared == OfficeFormat.pptx) {
      return declared;
    }
    // No usable extension: look at part names in the local headers.
    final text = String.fromCharCodes(
      h.map((b) => b < 0x20 || b > 0x7E ? 0x2E : b),
    );
    if (text.contains('word/')) return OfficeFormat.docx;
    if (text.contains('xl/')) return OfficeFormat.xlsx;
    if (text.contains('ppt/')) return OfficeFormat.pptx;
    return OfficeFormat.unknown;
  }

  /// Null when the first entry is not `mimetype`; [OfficeFormat.unknown] when
  /// it is but its content is not recognised.
  static OfficeFormat? _odfFormat(Uint8List h) {
    if (h.length < 38 ||
        h[0] != 0x50 ||
        h[1] != 0x4B ||
        h[2] != 0x03 ||
        h[3] != 0x04) {
      return null;
    }
    final nameLen = h[26] | (h[27] << 8);
    final extraLen = h[28] | (h[29] << 8);
    if (nameLen != 8 || h.length < 30 + nameLen) return null;
    final name = String.fromCharCodes(h.sublist(30, 30 + nameLen));
    if (name != 'mimetype') return null;
    final start = 30 + nameLen + extraLen;
    final end = start + 80 < h.length ? start + 80 : h.length;
    if (start >= end) return OfficeFormat.unknown;
    final content = String.fromCharCodes(
      h.sublist(start, end).map((b) => b < 0x20 || b > 0x7E ? 0x20 : b),
    );
    if (content.contains('opendocument.text')) return OfficeFormat.odt;
    if (content.contains('opendocument.spreadsheet')) return OfficeFormat.ods;
    if (content.contains('opendocument.presentation')) return OfficeFormat.odp;
    return OfficeFormat.unknown;
  }

  static bool _looksLikeText(Uint8List h) {
    final n = h.length < 512 ? h.length : 512;
    for (var i = 0; i < n; i++) {
      final b = h[i];
      if (b == 0) return false;
    }
    return true;
  }
}
