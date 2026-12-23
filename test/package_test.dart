import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:deskora/ime/editor.dart';
import 'package:deskora/library/store.dart';
import 'package:deskora/packages/format.dart';
import 'package:deskora/packages/archive_io.dart';

final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNg+M/wHwAEAQH/cetH5QAAAABJRU5ErkJggg==',
);

const theme = {
  'color': '#4C7298',
  'highlight': '#2B558A',
  'light': 65,
  'shade': 26,
  'size': 2,
  'font': 19,
  'fit': 'contain',
  'image': 'assets/background.png',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Library lib;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('deskora-package-');
    lib = await Library.open(Directory(p.join(root.path, 'library')));
  });

  tearDown(() async {
    lib.close();
    await root.delete(recursive: true);
  });

  Future<File> zip(
    Iterable<ArchiveFile> entries, {
    String extension = 'imeskin',
  }) {
    final archive = Archive();
    entries.forEach(archive.addFile);
    return File(p.join(root.path, "fixture.$extension"))
        .writeAsBytes(ZipEncoder().encode(archive));
  }

  List<ArchiveFile> legacy() => [
    ArchiveFile.string(
      'manifest.json',
      '{"name":"Coast","version":"0.1-prototype","target":"zh-CN-candidate-preview"}',
    ),
    ArchiveFile.string('theme.json', jsonEncode(theme)),
    ArchiveFile.bytes('assets/background.png', png),
  ];

  Future<void> expectZipRejected(
    File file, {
    Set<String> extensions = const {'png'},
    String? message,
  }) async {
    var opened = false;
    await expectLater(
      withExtractedZip(file, (_) async {
        opened = true;
      }, extensions: extensions),
      message == null
          ? throwsFormatException
          : throwsA(
              isA<FormatException>().having(
                (e) => e.message,
                'message',
                message,
              ),
            ),
    );
    expect(opened, isFalse);
  }

  test('R3 路径冲突整包失败', () async {
    final caseCollision = await zip([
      ...legacy(),
      ArchiveFile.bytes('Assets/Background.PNG', png),
    ]);
    await expectZipRejected(caseCollision, extensions: {'json', 'png'});
    await expectLater(readBundle(caseCollision, lib), throwsFormatException);
    expect(
      await lib.staging
          .list()
          .where((file) => p.basename(file.path) != '.lock')
          .toList(),
      isEmpty,
    );
    expect(await lib.search(), isEmpty);
  });

  test('旧版兼容', () async {
    final bundle = await readBundle(await zip(legacy()), lib);
    expect(bundle.modules['ime']!['fit'], 'contain');
    expect(bundle.modules['ime']!['font'], 19);
    expect(await lib.resolve(bundle.assets.single).readAsBytes(), png);
  });

  test('新版、旧版皮肤先验证草稿，失败不保留图片或版本', () async {
    final source = await File(p.join(root.path, 'source.png'))
        .writeAsBytes(png);
    final sender = await Library.open(Directory(p.join(root.path, 'sender')));
    addTearDown(sender.close);
    final image = await sender.ingest(source);
    final current = File(p.join(root.path, 'invalid.imeskin'));
    await writeBundle(
      Bundle(
        kind: 'ime',
        name: '参数无效',
        modules: {
          'ime': {'image': image, 'font': 99},
        },
        assets: {image},
      ),
      current,
      sender,
    );
    final old = await zip(
      legacy()
        ..[1] = ArchiveFile.string(
          'theme.json',
          jsonEncode({...theme, 'font': 99}),
        ),
      extension: 'zip',
    );
    for (final file in [current, old]) {
      await expectLater(readBundle(file, lib), throwsFormatException);
      await expectLater(importSkin(file, lib), throwsFormatException);
      expect(await lib.search(), isEmpty);
      expect(await lib.assets.list().toList(), isEmpty);
      expect(await lib.versions('ime'), isEmpty);
    }
  });

  test('新版输入法模块仅报告不支持，不发布包内图片', () async {
    final id = sha256.convert(png).toString();
    final file = await zip([
      ArchiveFile.string(
        'manifest.json',
        jsonEncode({
          'version': 1,
          'kind': 'ime',
          'name': '未来皮肤',
          'modules': [
            {
              'id': 'ime',
              'version': 2,
              'config': {'image': id},
              'requires': [],
            },
          ],
          'files': [
            {'path': 'assets/bg.png', 'length': png.length, 'sha256': id},
          ],
        }),
      ),
      ArchiveFile.bytes('assets/bg.png', png),
    ]);
    expect((await readBundle(file, lib)).skippedModules, {'ime': 2});
    expect((await importSkin(file, lib)).status, ImportStatus.unsupported);
    expect(await lib.search(), isEmpty);
    expect(await lib.assets.list().toList(), isEmpty);
    expect(await lib.versions('ime'), isEmpty);
  });

  test('皮肤和方案导出补全扩展名后不得覆盖未确认的同名文件', () async {
    for (final kind in ['ime', 'scheme']) {
      final bundle = Bundle(
        kind: kind,
        name: '测试',
        modules: {'ime': {}},
        assets: {},
      );
      final selected = p.join(root.path, '导出');
      final suffix = kind == 'ime' ? '.imeskin' : '.zyscheme';
      final existing = await File('$selected$suffix').writeAsString('原始内容');
      await expectLater(
        writeSelectedBundle(bundle, selected, lib),
        throwsFormatException,
      );
      expect(await existing.readAsString(), '原始内容');
      final copy = p.join(root.path, '导出副本');
      final output = await writeSelectedBundle(bundle, copy, lib);
      expect(output.path, '$copy$suffix');
      expect((await readBundle(output, lib)).name, '测试');
    }
  });

  for (final path in [
    'C:/disk.png',
    '/absolute.png',
    '../outside.png',
    'assets/../inside.png',
    'assets/CON.png',
    'NUL .png',
    'assets/image.png:alternate.png',
    'assets/setup.exe',
    'assets/trailing. /image.png',
  ]) {
    test('拒绝不安全的路径或扩展名 $path', () async {
      final fixture = await zip([ArchiveFile.bytes(path, png)]);
      await expectZipRejected(fixture);
    });
  }
  test('拒绝符号链接、重解析点和可执行权限', () async {
    for (final mode in [0xa1ff0000, 0x400, 0x81ed0000, 0x21a40000]) {
      final fixture = await zip(legacy());
      await mutateFirstEntry(fixture, (data, central) {
        data.setUint32(central + 38, mode, Endian.little);
      });
      await expectLater(readBundle(fixture, lib), throwsFormatException);
    }
    expect(await lib.search(), isEmpty);
  });

  test('合法嵌套路径和显式目录进入解包回调', () async {
    final fixture = await zip([
      ArchiveFile.directory('assets'),
      ArchiveFile.bytes('assets/background.png', png),
      ArchiveFile.bytes('assets/second.png', png),
    ]);
    await withExtractedZip(fixture, (files) async {
      expect(
        files.keys,
        unorderedEquals(['assets/background.png', 'assets/second.png']),
      );
      for (final file in files.values) {
        expect(await file.readAsBytes(), png);
      }
    }, extensions: {'png'});
  });

  test('拒绝目录大小写冲突及文件占用父目录的路径', () async {
    for (final paths in [
      ['assets/first.png', 'Assets/second.png'],
      ['assets.png', 'assets.png/second.png'],
    ]) {
      final fixture = await zip([
        for (final path in paths) ArchiveFile.bytes(path, png),
      ]);
      await expectZipRejected(fixture);
    }
  });

  test('拒绝本地路径与目录不一致以及完全重复的路径', () async {
    var fixture = await zip([ArchiveFile.bytes('assets/sample.png', png)]);
    await mutateFirstEntry(fixture, (data, central) {
      data.setUint8(30, 65);
    });
    await expectZipRejected(fixture);
    fixture = await zip([
      ArchiveFile.bytes('assets/sample.png', png),
      ArchiveFile.bytes('assets/second.png', png),
    ]);
    final bytes = await fixture.readAsBytes();
    final target = ascii.encode('assets/sample.png');
    final source = ascii.encode('assets/second.png');
    for (var at = 0; at <= bytes.length - source.length; at++) {
      if (source.indexed.every((entry) => bytes[at + entry.$1] == entry.$2)) {
        bytes.setRange(at, at + target.length, target);
      }
    }
    await fixture.writeAsBytes(bytes);
    await expectZipRejected(fixture);
  });

  test('拒绝过深目录，深度上限内的路径可以读取', () async {
    final allowed = '${'a/' * 32}image.png';
    final fixture = await zip([ArchiveFile.bytes(allowed, png)]);
    await withExtractedZip(fixture, (files) async {
      expect(await files[allowed]!.readAsBytes(), png);
    }, extensions: {'png'});
    final deep = await zip([ArchiveFile.bytes('a/$allowed', png)]);
    await expectZipRejected(deep, message: 'ZIP 目录深度超限');
  });

  test('拒绝累计路径大小超限的普通 ZIP', () async {
    final segment = 'a' * 240;
    final tail = List.filled(16, segment).join('/');
    final fixture = await zip([
      for (var i = 0; i < 280; i++)
        ArchiveFile.bytes('$i/$tail/image.png', png),
    ]);
    await expectZipRejected(fixture, message: 'ZIP 累计路径大小超限');
  });

  test('普通 ZIP 解压支持 Deflate 并核对实际长度和 CRC', () async {
    final payload = 'abc' * 25000;
    Future<File> compressed() => zip([
      ArchiveFile.string('folder/sample.txt', payload)
        ..compression = CompressionType.deflate,
    ]);
    Future<String> extract(File file) => withExtractedZip(
      file,
      (files) => files['folder/sample.txt']!.readAsString(),
      extensions: {'txt'},
    );
    final fixture = await compressed();
    final data = ByteData.sublistView(await fixture.readAsBytes());
    expect(data.getUint16(8, Endian.little), 8);
    expect(await extract(fixture), payload);

    await mutateFirstEntry(fixture, (data, central) {
      data.setUint32(22, 1, Endian.little);
      data.setUint32(central + 24, 1, Endian.little);
    });
    await expectLater(extract(fixture), throwsFormatException);

    await compressed();
    await mutateFirstEntry(fixture, (data, central) {
      data.setUint32(14, 0, Endian.little);
      data.setUint32(central + 16, 0, Endian.little);
    });
    await expectLater(extract(fixture), throwsFormatException);
  });

  test('条目数量、单项及总解压长度在展开前检查', () async {
    final count = await zip([
      for (var i = 0; i < 513; i++) ArchiveFile.string('$i.txt', 'x'),
    ]);
    Future<void> extract(File file) => withExtractedZip(
      file,
      (_) async => fail('超限压缩包进入回调'),
      extensions: {'txt'},
    );
    await expectLater(extract(count), throwsFormatException);

    for (final (count, length) in [(1, 0x02000001), (17, 0x02000000)]) {
      final fixture = await zip([
        for (var i = 0; i < count; i++)
          ArchiveFile.string('$i.txt', 'x' * 1000)
            ..compression = CompressionType.deflate,
      ]);
      await mutateFirstEntry(fixture, (data, central) {
        for (var i = 0; i < count; i++) {
          final local = data.getUint32(central + 42, Endian.little);
          data.setUint32(local + 22, length, Endian.little);
          data.setUint32(central + 24, length, Endian.little);
          central +=
              46 +
              data.getUint16(central + 28, Endian.little) +
              data.getUint16(central + 30, Endian.little) +
              data.getUint16(central + 32, Endian.little);
        }
      });
      await expectLater(extract(fixture), throwsFormatException);
    }
  });

  test('清单校验值、长度、禁止字段和无效资源都会阻止整包入库', () async {
    final digest = sha256.convert(png).toString();
    final corrupt = png.sublist(0, 24);
    final large = Uint8List.fromList(png);
    ByteData.sublistView(large)
      ..setUint32(16, 8000)
      ..setUint32(20, 6000);
    final badAssets = [corrupt, large];
    for (final variant in [
      'length',
      'hash',
      'path',
      'key',
      'corrupt',
      'pixels',
    ]) {
      final assets = <String, List<int>>{'assets/ok.png': png};
      if (variant == 'corrupt' || variant == 'pixels') {
        assets['assets/other.png'] = badAssets[variant == 'corrupt' ? 0 : 1];
      }
      final records = [
        for (final entry in assets.entries)
          {
            'path': entry.key,
            'length': variant == 'length' ? 1 : entry.value.length,
            'sha256': variant == 'hash'
                ? '0' * 64
                : sha256.convert(entry.value).toString(),
          },
      ];
      final fixture = await zip([
        ArchiveFile.string(
          'manifest.json',
          jsonEncode({
            'version': 1,
            'kind': 'ime',
            'name': '方案',
            'modules': [
              {
                'id': 'ime',
                'version': 1,
                'requires': [],
                'config': {
                  'image': variant == 'path' ? r'C:\local\image.png' : digest,
                  if (variant == 'key') 'registry': 'hidden',
                },
              },
            ],
            'files': records,
          }),
        ),
        for (final entry in assets.entries)
          ArchiveFile.bytes(entry.key, entry.value),
      ]);
      await expectLater(
        readBundle(fixture, lib),
        throwsFormatException,
        reason: variant,
      );
      expect(await lib.search(), isEmpty);
      expect(await lib.assets.list().toList(), isEmpty);
    }
  });

  test('完整但未支持的模块只显示清单并明确跳过', () async {
    final fixture = await zip([
      ArchiveFile.string(
        'manifest.json',
        jsonEncode({
          'version': 1,
          'kind': 'scheme',
          'name': '方案',
          'modules': [
            {
              'id': 'ime',
              'version': 1,
              'requires': [],
              'config': {'font': 19},
            },
            {
              'id': 'future',
              'version': 7,
              'requires': ['future.preview'],
              'config': {'mode': 'other'},
            },
          ],
          'files': [],
        }),
      ),
    ], extension: 'zyscheme');
    final bundle = await readBundle(fixture, lib);
    expect(bundle.modules, {
      'ime': {'font': 19},
    });
    expect(bundle.skippedModules, {'future': 7});
    expect(bundle.requires['future'], ['future.preview']);
  });

  test('发布第二项资源失败时撤销本批次第一项', () async {
    final other = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==',
    );
    final firstId = sha256.convert(png).toString();
    final otherId = sha256.convert(other).toString();
    final blocked = await File(p.join(lib.assets.path, '$otherId.png'))
        .writeAsBytes(png);
    final fixture = await zip([
      ArchiveFile.string(
        'manifest.json',
        jsonEncode({
          'version': 1,
          'kind': 'ime',
          'name': '方案',
          'modules': [
            {
              'id': 'ime',
              'version': 1,
              'requires': [],
              'config': {'image': firstId},
            },
          ],
          'files': [
            {
              'path': 'assets/first.png',
              'length': png.length,
              'sha256': firstId,
            },
            {
              'path': 'assets/other.png',
              'length': other.length,
              'sha256': otherId,
            },
          ],
        }),
      ),
      ArchiveFile.bytes('assets/first.png', png),
      ArchiveFile.bytes('assets/other.png', other),
    ]);
    await expectLater(readBundle(fixture, lib), throwsFormatException);
    expect(await lib.search(), isEmpty);
    expect(await blocked.readAsBytes(), png);
    expect(
      await File(p.join(lib.assets.path, '$firstId.png')).exists(),
      isFalse,
    );
  });

  test('单包和整包往返保留资源字节及配置', () async {
    final source = await File(p.join(root.path, 'source.png'))
        .writeAsBytes(png);
    final id = await lib.ingest(source);
    final receiver = await Library.open(
      Directory(p.join(root.path, 'receiver')),
    );
    addTearDown(receiver.close);

    for (final kind in ['ime', 'scheme']) {
      final modules = <String, Map<String, Object?>>{
        'ime': {...theme, 'image': id},
        if (kind == 'scheme')
          'colors': {
            'systemDark': true,
            'appsDark': false,
            'accent': '#316288',
            'transparency': true,
          },
      };
      final extension = kind == 'ime' ? 'imeskin' : 'zyscheme';
      final out = File(p.join(root.path, 'export.$extension'));
      await writeBundle(
        Bundle(
          kind: kind,
          name: '晴屿听潮',
          modules: modules,
          assets: {id},
          requires: const {
            'ime': ['ime.preview'],
          },
        ),
        out,
        lib,
      );
      final restored = await readBundle(out, receiver);
      expect(restored.name, '晴屿听潮');
      expect(restored.kind, kind);
      expect(restored.modules, modules);
      expect(restored.requires['ime'], ['ime.preview']);
      expect(restored.assets, {id});
      expect(await receiver.resolve(id).readAsBytes(), png);
    }
  });
}

Future<void> mutateFirstEntry(
  File fixture,
  void Function(ByteData data, int central) mutate,
) async {
  final bytes = await fixture.readAsBytes();
  final data = ByteData.sublistView(bytes);
  final central = data.getUint32(bytes.length - 6, Endian.little);
  mutate(data, central);
  await fixture.writeAsBytes(bytes);
}
