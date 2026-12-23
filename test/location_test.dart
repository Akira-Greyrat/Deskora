import 'dart:io';

import 'package:deskora/library/location.dart';
import 'package:deskora/library/store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('便携标记启用独立数据目录，移动程序后仍能打开原有方案', () async {
    final root = await Directory.systemTemp.createTemp('deskora-portable-');
    addTearDown(() => root.delete(recursive: true));
    final app = await Directory(p.join(root.path, 'Deskora')).create();
    final exe = p.join(app.path, 'Deskora.exe');
    expect(portableSupportDirectory(exe), isNull);
    await File(p.join(app.path, 'portable.flag')).create();
    final support = portableSupportDirectory(exe)!;
    expect(support.path, p.join(app.path, 'UserData'));
    final library = await Library.open(await libraryDirectory(support));
    try {
      await library.save('colors', '海岸', {'appsDark': true}, {});
    } finally {
      library.close();
    }
    final moved = await app.rename(p.join(root.path, '新目录 Deskora'));
    final next = portableSupportDirectory(p.join(moved.path, 'Deskora.exe'))!;
    final reopened = await Library.open(await libraryDirectory(next));
    try {
      expect((await reopened.versions('colors')).single['name'], '海岸');
    } finally {
      reopened.close();
    }
  });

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
