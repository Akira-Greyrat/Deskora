import 'dart:io';

import 'package:deskora/library/location.dart';
import 'package:deskora/library/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('新安装使用 Deskora 目录，旧库原地复用，两者并存时使用新库', () async {
    final root = await Directory.systemTemp.createTemp('deskora-location-');
    addTearDown(() => root.delete(recursive: true));
    final support = Directory(p.join(root.path, 'Akira-Greyrat', 'Deskora'));
    final current = Directory(p.join(support.path, 'library'));
    final legacy = Directory(
      p.join(root.path, 'com.example', 'zhiyu', 'library'),
    );
    await legacy.create(recursive: true);
    expect((await libraryDirectory(support)).path, current.path);
    final original = await Library.open(legacy);
    try {
      await original.save('colors', '海岸', {'appsDark': true}, {});
    } finally {
      original.close();
    }
    final chosen = await libraryDirectory(support);
    expect(chosen.path, legacy.path);
    final reopened = await Library.open(chosen);
    try {
      expect((await reopened.versions('colors')).single['name'], '海岸');
    } finally {
      reopened.close();
    }
    expect(await current.exists(), isFalse);
    await current.create(recursive: true);
    expect((await libraryDirectory(support)).path, current.path);
    expect(await File(p.join(legacy.path, 'library.sqlite')).exists(), isTrue);
  });
}
