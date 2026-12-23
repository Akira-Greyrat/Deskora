import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

final _getFileAttributes = Platform.isWindows
    ? DynamicLibrary.open('kernel32.dll').lookupFunction<
        Uint32 Function(Pointer<Utf16>),
        int Function(Pointer<Utf16>)
      >('GetFileAttributesW')
    : null;

int? windowsFileAttributes(String path) {
  final read = _getFileAttributes;
  if (read == null) return null;
  final pointer = path.toNativeUtf16();
  try {
    final flags = read(pointer);
    return flags == 0xffffffff ? null : flags;
  } finally {
    malloc.free(pointer);
  }
}

/// Checks all path components, including Windows junctions and other reparse
/// points that dart:io can otherwise report as ordinary directories.
bool isLinkedImportPath(String path) {
  var current = p.normalize(p.absolute(path));
  while (true) {
    if (FileSystemEntity.typeSync(current, followLinks: false) ==
        FileSystemEntityType.link) {
      return true;
    }
    if (((windowsFileAttributes(current) ?? 0) & 0x400) != 0) return true;
    final parent = p.dirname(current);
    if (parent == current) return false;
    current = parent;
  }
}
