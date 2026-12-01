import 'dart:typed_data';

import '../../container/stored_zip.dart';
import '../../container/zip_index.dart';
import '../../limits.dart';

export '../../container/stored_zip.dart' show buildStoredZip;

/// A [ZipIndex] over [files], or an empty one when there are none.
ZipIndex mediaZipIndex(
  Map<String, Uint8List> files, {
  ResourceLimits limits = ResourceLimits.defaults,
}) {
  if (files.isEmpty) return ZipIndex.empty(limits: limits);
  return ZipIndex.parse(buildStoredZip(files), limits: limits);
}
