import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show AppExitResponse;

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:deskora/cursor/grid.dart';
import 'package:deskora/library/store.dart';
import 'package:deskora/main.dart';
import 'package:deskora/packages/format.dart';
import 'package:deskora/cursor/decode.dart';
import 'package:deskora/cursor/roles.dart';

Uint8List le(Iterable<int> values, int width) => Uint8List.fromList([
  for (final value in values)
    for (var i = 0; i < width; i++) (value >> (i * 8)) & 255,
]);

List<int> chunk(String type, List<int> data) => [
  ...ascii.encode(type),
  ...le([data.length], 4),
  ...data,
  if (data.length.isOdd) 0,
];

List<int> dib(int size) => [
  ...le([40, size, size * 2], 4),
  ...le([1, 32], 2),
  ...List.filled(24, 0),
  for (var i = 0; i < size * size; i++) ...[0x20, 0x40, 0x80, 0xff],
  ...List.filled(((size + 31) ~/ 32) * 4 * size, 0),
];

Uint8List cur(
  List<({int size, int x, int y})> sizes, {
  Map<int, List<int>> images = const {},
}) {
  final table = <int>[];
  final body = <int>[];
  for (final (:size, :x, :y) in sizes) {
    final image = images[size] ?? dib(size);
    table.addAll([
      size,
      size,
      0,
      0,
      ...le([x, y], 2),
      ...le([image.length, 6 + 16 * sizes.length + body.length], 4),
    ]);
    body.addAll(image);
  }
  return Uint8List.fromList([
    ...le([0, 2, sizes.length], 2),
    ...table,
    ...body,
  ]);
}

Uint8List ani(List<int> sequence, {int? count}) => Uint8List.fromList(
  chunk('RIFF', [
    ...ascii.encode('ACON'),
    ...chunk(
      'anih',
      le([36, count ?? 2, sequence.length, 0, 0, 0, 0, 6, 3], 4),
    ),
    ...chunk('rate', le([6, 12, 6], 4)),
    ...chunk('seq ', le(sequence, 4)),
    ...chunk('LIST', [
      ...ascii.encode('fram'),
      ...chunk('icon', cur([(size: 8, x: 2, y: 7)])),
      ...chunk('icon', cur([(size: 8, x: 5, y: 4)])),
    ]),
  ]),
);

List<int> pngChunk(String tag, List<int> bytes) {
  final data = [...ascii.encode(tag), ...bytes];
  final size = ByteData(4)..setUint32(0, bytes.length);
  final crc = ByteData(4)..setUint32(0, getCrc32(data));
  return [...size.buffer.asUint8List(), ...data, ...crc.buffer.asUint8List()];
}

List<int> brokenPng(int size) {
  final header = ByteData(13)
    ..setUint32(0, size)
    ..setUint32(4, size)
    ..setUint8(8, 8)
    ..setUint8(9, 6);
  return [
    137,
    80,
    78,
    71,
    13,
    10,
    26,
    10,
    ...pngChunk('IHDR', header.buffer.asUint8List()),
    ...pngChunk('IDAT', [0x78, 0x9c]),
    ...pngChunk('IEND', []),
  ];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('指针草稿退出守卫', () {
    late Directory temp;
    late Library library;
    late CursorSet draft;
    setUp(() async {
      temp = await Directory.systemTemp.createTemp('deskora-cursor-exit-');
      library = await Library.open(Directory(p.join(temp.path, 'library')));
      final source = await File(p.join(temp.path, 'Arrow.cur'))
          .writeAsBytes(cur([(size: 8, x: 1, y: 2)]));
      draft = await importCursorSet(library, source.path);
    });
    tearDown(() async {
      library.close();
      await temp.delete(recursive: true);
    });

    Future<void> showEditor(
      WidgetTester tester,
      CursorSet initial,
      ValueChanged<String> navigate,
    ) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        DeskoraApp(
          home: CursorEditor(
            library: library,
            initial: initial,
            onNavigate: navigate,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('指针弹窗支持搜索，切换和选择期间没有进度条', (tester) async {
      await showEditor(tester, draft, (_) {});
      await tester.tap(find.text('帮助选择'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('更换指针 · 帮助选择'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      final search = find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(EditableText),
      );
      await tester.enterText(search, 'missing');
      await tester.pumpAndSettle();
      expect(find.text('没有匹配的指针文件'), findsOneWidget);
      await tester.enterText(search, 'arrow');
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.text('Arrow.cur'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Arrow.cur'), findsNWidgets(2));
    });

    testWidgets('关闭可取消，替换前先保存并能打开新版本', (tester) async {
      await showEditor(tester, draft, (_) => fail('不应切页'));
      final closing = tester.binding.handleRequestAppExit();
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(await closing, AppExitResponse.cancel);
      await tester.tap(find.text('打开已保存'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('打开已保存的指针方案'), findsOneWidget);
      final version = (await library.versions('cursor')).single;
      expect(
        (await library.loadVersion(version['id'] as int))['roles'],
        draft.roles,
      );
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      expect(await tester.binding.handleRequestAppExit(), AppExitResponse.exit);
    });

    for (final conflict in [true, false]) {
      testWidgets('${conflict ? "角色冲突" : "空映射"}保存失败后留在编辑器，舍弃才切页', (
        tester,
      ) async {
        String? target;
        final invalid = CursorSet(
          draft.name,
          draft.assets,
          conflict ? draft.roles : {},
          conflict ? {'Help'} : {},
        );
        await showEditor(tester, invalid, (label) => target = label);
        final closing = tester.binding.handleRequestAppExit();
        await tester.pumpAndSettle();
        await tester.tap(find.text('保存'));
        await tester.pumpAndSettle();
        expect(await closing, AppExitResponse.cancel);
        expect(
          find.textContaining(conflict ? '请先确认' : '请至少分配'),
          findsOneWidget,
        );
        expect(await library.versions('cursor'), isEmpty);
        expect(target, isNull);
        await tester.tap(find.byKey(const ValueKey('我的方案')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('舍弃'));
        await tester.pumpAndSettle();
        expect(target, '我的方案');
      });
    }
  });

  test('ANI 拒绝最大尺寸之外的损坏 PNG', () async {
    final bad = cur(
      [(size: 8, x: 2, y: 1), (size: 32, x: 3, y: 4)],
      images: {8: brokenPng(8)},
    );
    final bytes = chunk('RIFF', [
      ...ascii.encode('ACON'),
      ...chunk('anih', le([36, 1, 1, 0, 0, 0, 0, 6, 1], 4)),
      ...chunk('LIST', [...ascii.encode('fram'), ...chunk('icon', bad)]),
    ]);
    final directory = await Directory.systemTemp.createTemp('deskora-bad-ani-');
    addTearDown(() => directory.delete(recursive: true));
    final library = await Library.open(
      Directory(p.join(directory.path, 'library')),
    );
    addTearDown(library.close);
    final source = await File(p.join(directory.path, 'Wait.ani'))
        .writeAsBytes(bytes);
    await expectLater(
      importCursorSet(library, source.path),
      throwsFormatException,
    );
    expect(await library.search(kind: 'cursor'), isEmpty);
  });

  test('编号文件强制匹配完整的标准角色名称，冲突保持待确认', () {
    final mapped = resolveCursorRoles([
      '01_Arrow.cur',
      'nested/002-HELP.CUR',
      '03. AppStarting.cur',
      '004 Wait.ani',
      '05-IBeam.cur',
      'text.cur',
      '01Arrow.cur',
      '07_CustomArrow.cur',
      '08_Person_extra.cur',
      '09_Normal.cur',
    ], []);
    expect(mapped.roles, {
      'Arrow': '01_Arrow.cur',
      'Help': 'nested/002-HELP.CUR',
      'AppStarting': '03. AppStarting.cur',
      'Wait': '004 Wait.ani',
    });
    expect(mapped.conflicts, {'IBeam'});
  });

  test('完整与缺项 ZIP 可保存、重开并跨库传递指针方案', () async {
    final temp = await Directory.systemTemp.createTemp('deskora-cursor-test-');
    addTearDown(() => temp.delete(recursive: true));
    final library = await Library.open(Directory(p.join(temp.path, 'first')));
    addTearDown(library.close);
    final other = await Library.open(Directory(p.join(temp.path, 'other')));
    addTearDown(other.close);

    for (final full in [true, false]) {
      final selected = full ? cursorRoles.keys : ['Arrow', 'Wait'];
      final archive = Archive();
      for (final (i, role) in selected.indexed) {
        archive.addFile(
          ArchiveFile.bytes(
            role == 'Wait' ? 'theme/Wait.ani' : 'theme/$role.cur',
            role == 'Wait' ? ani([0, 1, 0]) : cur([(size: 32, x: i, y: 3)]),
          ),
        );
      }
      archive.addFile(ArchiveFile.string('theme/Hand.jpg', '排版参考'));
      final zip = await File(p.join(temp.path, 'cursors.zip'))
          .writeAsBytes(ZipEncoder().encode(archive));
      final draft = await importCursorSet(library, zip.path);
      expect(draft.roles.keys, selected);
      expect(draft.assets, hasLength(selected.length));
      expect(draft.conflicts, isEmpty);
      final refs = draft.roles.values.toSet();
      final config = <String, Object?>{'roles': draft.roles};
      final version = await library.save('cursor', draft.name, config, refs);
      final reopened = await openCursorSet(library, version, draft.name);
      expect(reopened.roles, draft.roles);
      expect(
        reopened.assets[reopened.roles['Wait']]!.frames.map((frame) => frame.x),
        [2, 5, 2],
      );

      final scheme = File(p.join(temp.path, 'test-$full.zyscheme'));
      await writeBundle(
        Bundle(
          kind: 'scheme',
          name: '指针分享测试',
          modules: {'cursor': config},
          assets: refs,
        ),
        scheme,
        library,
      );
      final imported = await readBundle(scheme, other);
      expect(imported.modules['cursor'], config);
      final importedId = await other.save(
        'cursor',
        imported.name,
        imported.modules['cursor']!,
        imported.assets,
      );
      expect(
        (await openCursorSet(other, importedId, imported.name)).roles,
        draft.roles,
      );
    }
  });

  test('文件夹 INF 读取相对路径并保留越界角色待确认', () async {
    final temp = await Directory.systemTemp.createTemp(
      'deskora-cursor-folder-',
    );
    addTearDown(() => temp.delete(recursive: true));
    final library = await Library.open(Directory(p.join(temp.path, 'library')));
    addTearDown(library.close);
    final source = await Directory(p.join(temp.path, 'pack')).create();
    final file = File(p.join(source.path, 'custom.cur'));
    await file.writeAsBytes(cur([(size: 8, x: 2, y: 1)]));
    await File(p.join(source.path, 'setup.inf'))
        .writeAsString('[Cursors]\nArrow=custom.cur\nHand=../custom.cur');
    final draft = await importCursorSet(library, source.path);
    expect(draft.roles.keys, ['Arrow']);
    expect(draft.conflicts, {'Hand'});
    expect(draft.assets.values.single.frames.single.x, 2);
    await File(p.join(source.path, 'truncated.ani'))
        .writeAsBytes(ani([0, 2, 0]));
    await expectLater(
      importCursorSet(library, source.path),
      throwsFormatException,
    );
    expect(await library.search(kind: 'cursor'), hasLength(1));
  });
  test('R5 动画复用帧', () {
    final frames = decodeCursor(ani([0, 1, 0]));
    expect(frames.map((f) => f.x), [2, 5, 2]);
    expect(frames.map((f) => f.ms), [100, 200, 100]);
    expect(identical(frames[0].png, frames[2].png), isTrue);
  });

  test('静态指针检查每种尺寸并选择最大表示', () {
    final frame = decodeCursor(
      cur([(size: 8, x: 2, y: 1), (size: 32, x: 5, y: 7)]),
    ).single;
    expect(
      [frame.width, frame.height, frame.x, frame.y, frame.ms],
      [32, 32, 5, 7, 0],
    );
  });

  test('拒绝非法热点、偏移、截断和缺帧', () {
    for (final malformed in [
      cur([(size: 8, x: 8, y: 2)]),
      cur([(size: 8, x: 1, y: 2)])..[18] = 1,
      Uint8List.sublistView(cur([(size: 8, x: 1, y: 2)]), 0, 24),
      ani([0, 2, 0]),
      ani([0, 1, 0], count: 3),
    ]) {
      expect(() => decodeCursor(malformed), throwsFormatException);
    }
  });

  test('仅映射包内文件，忽略图片，冲突交由手动处理', () {
    expect(
      roleMap(['Arrow.cur', 'a/Hand.ani', 'b/Hand.cur', 'Wait.jpg'], null),
      {'Arrow': 'Arrow.cur'},
    );
    expect(
      roleMap([
        'Arrow.cur',
        'theme/point.cur',
      ], '[Cursors]\nArrow = ../point.cur'),
      isEmpty,
    );
    expect(
      roleMap([
        'Arrow.cur',
        'theme/point.cur',
      ], '[Cursors]\nArrow = theme\\POINT.cur'),
      {'Arrow': 'theme/point.cur'},
    );
  });
}
