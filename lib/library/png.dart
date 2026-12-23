import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;

/// The platform image codec can return partial frames for truncated PNGs.
/// Check the container before allowing the decoded result into the library.
bool validPngChunks(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  if (bytes.length < 57 ||
      data.getUint32(0) != 0x89504e47 ||
      data.getUint32(4) != 0x0d0a1a0a ||
      data.getUint32(8) != 13 ||
      data.getUint32(12) != 0x49484452) {
    return false;
  }
  var hasData = false;
  for (var at = 8; at + 12 <= bytes.length;) {
    final length = data.getUint32(at);
    final end = at + 8 + length;
    if (end + 4 > bytes.length) return false;
    final tag = data.getUint32(at + 4);
    if (getCrc32(Uint8List.sublistView(bytes, at + 4, end)) !=
        data.getUint32(end)) {
      return false;
    }
    if (tag == 0x49484452 && at != 8) return false; // IHDR
    if (tag == 0x49444154 && length > 0) hasData = true; // IDAT
    if (tag == 0x49454e44) {
      return length == 0 && end + 4 == bytes.length && hasData; // IEND
    }
    at = end + 4;
  }
  return false;
}
