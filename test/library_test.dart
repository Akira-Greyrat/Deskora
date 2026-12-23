import 'dart:convert';
import 'dart:io';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;
import 'package:crypto/crypto.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:deskora/library/store.dart';
import 'package:deskora/library/import_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temporary;
  late Directory root;
  late Library lib;

  setUp(() async {
    temporary = await Directory.systemTemp.createTemp('deskora-library-');
    root = Directory(p.join(temporary.path, 'library'));
    lib = await Library.open(root);
  });

  tearDown(() async {
    lib.close();
    await temporary.delete(recursive: true);
  });

  Future<File> image(String relative, {bool different = false}) async {
    final file = File(p.join(temporary.path, relative));
    await file.parent.create(recursive: true);
    return file.writeAsBytes(
      base64Decode(
        different
            ? 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg=='
            : 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNg+M/wHwAEAQH/cetH5QAAAABJRU5ErkJggg==',
      ),
    );
  }

  test('旧方案附件不出现在图标列表，单独导入同一文件后才显示并保留名称', () async {
    final source = File('windows/runner/resources/app_icon.ico');
    final hash = sha256.convert(await source.readAsBytes()).toString();
    final attached = await source.copy(p.join(temporary.path, '$hash.ico'));
    await lib.ingestAll({attached: hash});
    expect(await lib.importedIcons(), isEmpty);
    final independent = await lib.ingest(
      File('windows/runner/resources/app_icon_cobalt.ico'),
    );
    lib.close();
    // Reproduce the pre-migration database with both resource origins.
    final db = sqlite3.open(p.join(root.path, 'library.sqlite'));
    db.execute('DROP TABLE imported_icons');
    db.close();
    lib = await Library.open(root);
    expect((await lib.importedIcons()).single['id'], independent);
    expect(lib.resolve(hash).existsSync(), isTrue);
    expect(await lib.ingest(source), hash);
    lib.close();
    lib = await Library.open(root);
    expect(
      (await lib.importedIcons()).map((row) => row['name']),
      unorderedEquals(['app_icon.ico', 'app_icon_cobalt.ico']),
    );
  });

  test('R2 文件身份和留存', () async {
    final first = await image('one/first.png');
    final renamedCopy = await image('one/renamed.png');
    final differentSameName = await image('two/first.png', different: true);
    final a = await lib.ingest(first);
    expect(await lib.ingest(renamedCopy), a);
    expect(await lib.ingest(differentSameName), isNot(a));
    await lib.save('ime', '初雪', {'image': a}, {a});
    await first.delete();
    expect(lib.resolve(a).existsSync(), true);
    expect(await lib.remove(a), false);
  });

  test('解码后再次导入仍验证扩展名、源与库内文件的实际内容', () async {
    final source = await image('原图.png');
    final id = await lib.ingest(source);
    final copy = await image('副本.png');
    expect(await lib.ingest(copy), id);
    final corrupt = throwsA(
      isA<LibraryImportException>().having(
        (e) => e.status,
        'status',
        ImportStatus.corrupt,
      ),
    );
    await expectLater(lib.ingest(await image('伪装.jpg')), corrupt);
    final bytes = await source.readAsBytes();
    bytes[bytes.length ~/ 2] ^= 255;
    await source.writeAsBytes(bytes);
    await expectLater(lib.ingest(source), corrupt);
    await lib.resolve(id).writeAsBytes(bytes);
    await expectLater(lib.ingest(await image('另一个副本.png')), corrupt);
    expect(
      (await lib.search()).single['names'],
      unorderedEquals(['原图.png', '副本.png']),
    );
  });

  test('别名、收藏与版本索引重启后保留', () async {
    final first = await image('原图.png');
    final second = await image('新名称.png');
    final id = await lib.ingest(first);
    expect(await lib.ingest(second), id);
    await lib.favorite(id, true);
    final firstVersion = await lib.save('ime', '初雪', {'image': id}, {id});
    final secondVersion = await lib.save('ime', '初雪', {'image': null}, {});
    final backupId = await lib.ingest(await image('备份引用.png', different: true));
    await lib.saveBackup('ime', '手动恢复点', {'image': backupId}, {backupId});
    lib.close();
    lib = await Library.open(root);

    expect(secondVersion, greaterThan(firstVersion));
    expect(await lib.loadVersion(firstVersion), {'image': id});
    expect(await lib.loadVersion(secondVersion), {'image': null});
    final match = (await lib.search(
      kind: 'image',
      name: '新名称',
      favoritesOnly: true,
    )).single;
    expect(match['id'], id);
    expect(match['names'], unorderedEquals(['原图.png', '新名称.png']));
    expect(await lib.search(kind: 'sound'), isEmpty);
    expect(await lib.remove(id), isFalse);
    expect(await lib.remove(backupId), isFalse);
    await lib.favorite(id, false);
    expect(await lib.search(favoritesOnly: true), isEmpty);
  });

  test('写入中断不可见，重启只清理未引用的暂存和孤立资源', () async {
    final first = await image('源图.png');
    await expectLater(
      lib.ingest(
        first,
        beforeCommit: () async {
          expect(await lib.search(), isEmpty);
          throw StateError('模拟写入中断');
        },
      ),
      throwsStateError,
    );
    expect(await lib.search(), isEmpty);
    expect(await lib.assets.list().toList(), isEmpty);
    final id = await lib.ingest(first);
    await lib.save('ime', '初雪', {'image': id}, {id});
    final referenced = File(p.join(lib.staging.path, '$id.ingest-kept.part'));
    final unrelated = File(p.join(lib.staging.path, '其他文件.txt'));
    final interrupted = File(
      p.join(lib.staging.path, 'ingest-interrupted.part'),
    );
    final orphan = File(p.join(lib.assets.path, '${'0' * 64}.png'));
    for (final file in [referenced, unrelated, interrupted, orphan]) {
      await file.writeAsString('partial');
    }
    lib.close();
    lib = await Library.open(root);
    expect(referenced.existsSync(), isTrue);
    expect(unrelated.existsSync(), isTrue);
    expect(interrupted.existsSync(), isFalse);
    expect(orphan.existsSync(), isFalse);
    expect(lib.resolve(id).existsSync(), isTrue);
  });

  test('多实例并发导入同一内容并保留来源名称', () async {
    final other = await Library.open(root);
    addTearDown(other.close);
    final first = await image('a.png');
    final second = await image('b.jpeg.png');
    final ids = await Future.wait([lib.ingest(first), other.ingest(second)]);
    expect(ids.toSet(), hasLength(1));
    expect((await lib.search()).single['names'], ['a.png', 'b.jpeg.png']);
    expect(await lib.remove(ids.first), isTrue);
    expect(await other.search(), isEmpty);
  });

  test('导入结果区分成功、缺项、不支持和损坏', () async {
    final good = await image('成功.png');
    final corrupt = File(p.join(temporary.path, '损坏.png'));
    await corrupt.writeAsBytes((await good.readAsBytes()).take(20).toList());
    final unsupported = File(p.join(temporary.path, '格式.txt'));
    await unsupported.writeAsString('text');
    final missing = p.join(temporary.path, '缺项.png');
    final results = await importPaths(lib, [
      good.path,
      missing,
      unsupported.path,
      corrupt.path,
    ]);
    expect(results.map((result) => result.status), [
      ImportStatus.success,
      ImportStatus.missing,
      ImportStatus.unsupported,
      ImportStatus.corrupt,
    ]);
  });

  test('文件夹导入跳过链接和 Windows junction', () async {
    final outside = await image('outside/未选择.png');
    final inside = await image('selected/已选择.png', different: true);
    final linked = p.join(inside.parent.path, 'linked');
    if (Platform.isWindows) {
      final result = await Process.run('cmd.exe', [
        '/d',
        '/c',
        'mklink',
        '/J',
        linked,
        outside.parent.path,
      ]);
      expect(result.exitCode, 0, reason: '${result.stdout}${result.stderr}');
    } else {
      await Link(linked).create(outside.parent.path);
    }
    final results = await importPaths(lib, [inside.parent.path]);
    expect(
      results.map((result) => result.status),
      unorderedEquals([ImportStatus.success, ImportStatus.unsupported]),
    );
    expect((await lib.search()).single['name'], '已选择.png');
    await expectLater(
      lib.ingest(File(p.join(linked, '未选择.png'))),
      throwsA(
        isA<LibraryImportException>().having(
          (e) => e.status,
          'status',
          ImportStatus.unsupported,
        ),
      ),
    );
  });

  test('合法的 DIB 指针、图标和 PCM 声音仍可导入', () async {
    final names = ['valid.cur', 'valid.ico', 'valid.wav'];
    for (final extension in ['cur', 'ico']) {
      final bytes = ByteData(70)
        ..setUint16(2, extension == 'cur' ? 2 : 1, Endian.little)
        ..setUint16(4, 1, Endian.little)
        ..setUint8(6, 1)
        ..setUint8(7, 1)
        ..setUint32(14, 48, Endian.little)
        ..setUint32(18, 22, Endian.little)
        ..setUint32(22, 40, Endian.little)
        ..setUint32(26, 1, Endian.little)
        ..setUint32(30, 2, Endian.little)
        ..setUint16(34, 1, Endian.little)
        ..setUint16(36, 32, Endian.little)
        ..setUint32(62, 0xff00ffff);
      await File(p.join(temporary.path, 'valid.$extension'))
          .writeAsBytes(bytes.buffer.asUint8List());
    }
    final wav = ByteData(46)
      ..setUint32(0, 0x52494646)
      ..setUint32(4, 38, Endian.little)
      ..setUint32(8, 0x57415645)
      ..setUint32(12, 0x666d7420)
      ..setUint32(16, 16, Endian.little)
      ..setUint16(20, 1, Endian.little)
      ..setUint16(22, 1, Endian.little)
      ..setUint32(24, 8000, Endian.little)
      ..setUint32(28, 16000, Endian.little)
      ..setUint16(32, 2, Endian.little)
      ..setUint16(34, 16, Endian.little)
      ..setUint32(36, 0x64617461)
      ..setUint32(40, 2, Endian.little);
    await File(p.join(temporary.path, 'valid.wav'))
        .writeAsBytes(wav.buffer.asUint8List());
    final result = await importPaths(lib, [
      for (final name in names) p.join(temporary.path, name),
    ]);
    expect(
      result.map((entry) => entry.status),
      List.filled(3, ImportStatus.success),
    );
    expect(
      (await lib.search()).map((entry) => entry['name']),
      unorderedEquals(names),
    );
  });

  test('同内容重新导入后可删除，即使旧的暂存文件仍被锁定', () async {
    final first = await image('重复导入.png');
    final id = await lib.ingest(first);
    final asset = lib.resolve(id);
    await lib.remove(id);
    final stale = await first.copy(
      p.join(lib.staging.path, '${p.basename(asset.path)}.removed'),
    );
    final closeStale = _denyDelete(stale);
    try {
      expect(await lib.ingest(first), id);
      expect(await lib.remove(id), isTrue);
      expect(await lib.search(), isEmpty);
      expect(stale.existsSync(), isTrue);
    } finally {
      closeStale();
    }
    expect(await lib.ingest(first), id);
    expect(await lib.remove(id), isTrue);
  }, skip: !Platform.isWindows);

  test('重启恢复已暂存但索引尚未提交的删除', () async {
    final id = await lib.ingest(await image('保留.png'));
    final asset = lib.resolve(id);
    await lib.favorite(id, true);
    for (final suffix in ['.removed', '.removed.12345']) {
      final parked = await asset.rename(
        p.join(lib.staging.path, '${p.basename(asset.path)}$suffix'),
      );
      lib.close();
      lib = await Library.open(root);
      expect(parked.existsSync(), isFalse);
      expect(lib.resolve(id).path, asset.path);
      expect(await lib.search(favoritesOnly: true), hasLength(1));
    }
  });

  test('拒绝无有效图像的 CUR 和 ICO 以及无效 WAV 格式头', () async {
    for (final extension in ['cur', 'ico']) {
      final bytes = ByteData(23)
        ..setUint16(2, extension == 'cur' ? 2 : 1, Endian.little)
        ..setUint16(4, 1, Endian.little)
        ..setUint8(6, 1)
        ..setUint8(7, 1)
        ..setUint32(14, 1, Endian.little)
        ..setUint32(18, 22, Endian.little);
      await File(p.join(temporary.path, 'truncated.$extension'))
          .writeAsBytes(bytes.buffer.asUint8List());
    }
    final wav = ByteData(46)
      ..setUint32(0, 0x52494646)
      ..setUint32(4, 38, Endian.little)
      ..setUint32(8, 0x57415645)
      ..setUint32(12, 0x666d7420)
      ..setUint32(16, 16, Endian.little)
      ..setUint32(36, 0x64617461)
      ..setUint32(40, 2, Endian.little);
    await File(p.join(temporary.path, 'zero-fmt.wav'))
        .writeAsBytes(wav.buffer.asUint8List());
    final result = await importPaths(lib, [
      for (final name in ['truncated.cur', 'truncated.ico', 'zero-fmt.wav'])
        p.join(temporary.path, name),
    ]);
    expect(
      result.map((entry) => entry.status),
      List.filled(3, ImportStatus.corrupt),
    );
    expect(await lib.search(), isEmpty);
  });

  test('Windows 拒绝删除时保留可重试的索引，残留文件不阻止启动', () async {
    final first = await image('原图.png');
    final renamed = await image('别名.png');
    final id = await lib.ingest(first);
    await lib.ingest(renamed);
    await lib.favorite(id, true);
    final asset = lib.resolve(id);
    final orphan = await asset.copy(p.join(lib.assets.path, '${'0' * 64}.png'));
    final closeAsset = _denyDelete(asset);
    final closeOrphan = _denyDelete(orphan);
    try {
      await expectLater(lib.remove(id), throwsA(isA<FileSystemException>()));
      final entry = (await lib.search(favoritesOnly: true)).single;
      expect(entry['names'], unorderedEquals(['原图.png', '别名.png']));
      expect(lib.resolve(id).path, asset.path);
      final reopened = await Library.open(root);
      try {
        expect(await reopened.search(), hasLength(1));
        expect(orphan.existsSync(), isTrue);
      } finally {
        reopened.close();
      }
    } finally {
      closeAsset();
      closeOrphan();
    }
    expect(await lib.remove(id), isTrue);
    final reopened = await Library.open(root);
    try {
      expect(await reopened.search(), isEmpty);
      expect(orphan.existsSync(), isFalse);
    } finally {
      reopened.close();
    }
  }, skip: !Platform.isWindows);
}

void Function() _denyDelete(File file) {
  final kernel = DynamicLibrary.open('kernel32.dll');
  final open = kernel
      .lookupFunction<
        IntPtr Function(
          Pointer<Utf16>,
          Uint32,
          Uint32,
          Pointer<Void>,
          Uint32,
          Uint32,
          IntPtr,
        ),
        int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)
      >('CreateFileW');
  final close = kernel
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
  final path = file.path.toNativeUtf16();
  final handle = open(path, 0x80000000, 1, nullptr, 3, 0x80, 0);
  malloc.free(path);
  expect(handle, isNot(-1));
  return () => close(handle);
}
