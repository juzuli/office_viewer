import 'dart:typed_data';

/// The largest integer a JavaScript number holds exactly (2^53 - 1). Values
/// that must stay equal on the VM and under dart2js/dart2wasm are clamped to
/// it.
const int maxSafeInteger = 9007199254740991;

/// Reads a little-endian unsigned 64-bit integer without `ByteData.getUint64`,
/// which dart2js does not support.
///
/// The value is the same on every platform: anything at or beyond 2^53 reads
/// as [maxSafeInteger]. No real offset or size reaches that (the largest
/// document is far below 2^53 bytes), so it only ever turns a corrupt huge
/// field into "bigger than the file", never into a negative number.
int readUint64Le(ByteData data, int offset) {
  final low = data.getUint32(offset, Endian.little);
  final high = data.getUint32(offset + 4, Endian.little);
  if (high >= 0x200000) return maxSafeInteger;
  return high * 0x100000000 + low;
}
