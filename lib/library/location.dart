import 'dart:io';

import 'package:path/path.dart' as p;

import '../windows/import_path.dart';

/// Windows builds derive the support directory from the executable's company
/// and product. Keep an existing library in place, including its local paths.
Future<Directory> libraryDirectory(Directory support) async {
  final current = Directory(p.join(support.path, 'library'));
  if (await current.exists() ||
      p.basename(support.path) != 'Deskora' ||
      p.basename(support.parent.path) != 'Akira-Greyrat') {
    return current;
  }
  final legacy = Directory(
    p.join(support.parent.parent.path, 'com.example', 'zhiyu', 'library'),
  );
  final index = File(p.join(legacy.path, 'library.sqlite'));
  if (!isLinkedImportPath(index.path) && await index.exists()) {
    return legacy;
  }
  return current;
}
