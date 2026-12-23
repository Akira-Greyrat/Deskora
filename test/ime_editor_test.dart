import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show AppExitResponse;

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:deskora/ime/draft.dart';
import 'package:deskora/ime/editor.dart';
import 'package:deskora/ime/preview.dart';
import 'package:deskora/library/import_view.dart';
import 'package:deskora/library/store.dart';
import 'package:deskora/main.dart';
import 'package:deskora/packages/format.dart';

void main() {
  late Directory temp;
  late Library library;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('skin-');
    library = await Library.open(Directory('${temp.path}/first'));
  });
  tearDown(() async {
    library.close();
    await temp.delete(recursive: true);
  });
  testWidgets('R4 撤销与取消退出', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(DeskoraApp.desktop(library: library));
    await tester.pumpAndSettle();
    num currentLight() =>
        tester.widget<ImePreview>(find.byType(ImePreview)).draft.light;
    Future<void> press(Finder finder) async {
      await tester.tap(finder.first);
      await tester.pumpAndSettle();
    }

    expect(currentLight(), 65);
    final slider = find.byKey(const ValueKey('light'));
    final rect = tester.getRect(slider);
    // Forui's desktop thumb is 16 logical pixels wide.
    final travel = rect.width - 16;
    final gesture = await tester.startGesture(
      rect.centerLeft + Offset(8 + travel * .65, 0),
    );
    // Move the thumb in several updates while its track remains active.
    for (final target in [52, 37, 20, 20]) {
      final delta = (target - currentLight()) / 100 * travel;
      await gesture.moveBy(Offset(delta, 0));
      await tester.pump();
    }
    await gesture.up();
    await tester.pumpAndSettle();
    expect(currentLight(), 20);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.pumpAndSettle();
    expect(currentLight(), 65);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(currentLight(), 20);
    await press(find.bySemanticsLabel('撤销'));
    expect(currentLight(), 65);
    await press(find.bySemanticsLabel('重做'));
    await press(find.byKey(const ValueKey('鼠标指针')));
    await press(find.text('取消'));
    expect(currentLight(), 20);
    final closing = tester.binding.handleRequestAppExit();
    await tester.pumpAndSettle();
    await press(find.text('取消'));
    expect(await closing, AppExitResponse.cancel);
    expect(currentLight(), 20);
    tester.view.devicePixelRatio = 2;
    await tester.pumpAndSettle();
    expect(currentLight(), 20);
  });
  testWidgets('设置栏操作间距一致，文字配色左右对齐', (tester) async {
    tester.view.physicalSize = const Size(1440, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(DeskoraApp.desktop(library: library));
    await tester.pumpAndSettle();
    Rect button(String name) => tester.getRect(
      find.ancestor(
        of: find.text(name),
        matching: find.byWidgetPredicate((w) => w is OutlinedButton),
      ),
    );
    final reset = button('重置设置'),
        review = button('查看变更'),
        guide = button('手动设置与还原指南');
    expect(review.top - reset.bottom, closeTo(guide.top - review.bottom, .01));
    expect(review.top - reset.bottom, greaterThan(0));
    for (final b in [review, guide, button('#121F39'), button('#2B558A')]) {
      expect(b.right, closeTo(reset.right, .01));
    }
    expect(button('#121F39').left, button('#2B558A').left);
  });
  testWidgets('只保留晴屿听潮，预览上方没有场景工具栏', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(DeskoraApp.desktop(library: library));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('灵感模板')));
    await tester.pumpAndSettle();
    expect(templates.keys, ['晴屿听潮']);
    expect(find.text('模拟预览'), findsNothing);
    final last = find.byKey(const ValueKey('template-晴屿听潮'));
    expect(
      find.descendant(of: last, matching: find.byType(Image)),
      findsOneWidget,
    );
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(tester.widget<ImePreview>(find.byType(ImePreview)).name, '晴屿听潮');
  });
  testWidgets('我的皮肤可重新打开保存后的版本', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final initial = ImeDraft.fromMap({'light': 28, 'color': '#123456'});
    await initial.save(library, '本地皮肤');
    await tester.pumpWidget(DeskoraApp.desktop(library: library));
    await tester.pumpAndSettle();
    Future<void> press(Finder finder) async {
      await tester.tap(finder.first);
      await tester.pumpAndSettle();
    }

    final open = find.byKey(const ValueKey('我的皮肤'));
    await press(open);
    await press(find.text('本地皮肤'));
    expect(
      tester.widget<ImePreview>(find.byType(ImePreview)).draft.toMap(),
      initial.toMap(),
    );
    await press(find.bySemanticsLabel('重命名'));
    await tester.enterText(find.byType(TextFormField), '保存后的皮肤');
    await press(find.text('确定'));
    await press(find.text('保存草稿'));
    await press(find.byKey(const ValueKey('鼠标指针')));
    await press(find.byKey(const ValueKey('输入法皮肤')));
    await press(open);
    await press(find.text('保存后的皮肤'));
    final preview = tester.widget<ImePreview>(find.byType(ImePreview));
    expect(preview.name, '保存后的皮肤');
    expect(preview.draft.toMap(), initial.toMap());
  });
  test('新库往返', () async {
    final image = await library.ingest(File('assets/coast.jpg'));
    final data = {
      'image': image,
      'light': 65,
      'fit': '100% 100%',
      'font': 21,
      'size': 2,
      'shade': 90,
      'color': '#123456',
      'highlight': '#654321',
    };
    final draft = ImeDraft.fromMap(data);
    final version = await draft.save(library, '示例');
    expect(await library.loadVersion(version), data);
    expect(await library.remove(image), false);
    final file = File('${temp.path}/test.imeskin');
    await writeBundle(draft.bundle('示例'), file, library);
    final other = await Library.open(Directory('${temp.path}/other'));
    addTearDown(other.close);
    final result = await importSkin(file, other);
    expect(result.status, ImportStatus.success);
    final saved = (await other.versions('ime')).single;
    expect(saved['name'], '示例');
    expect(await other.loadVersion(saved['id'] as int), data);
    expect(other.resolve(image).existsSync(), true);
  });

  testWidgets('CUR 和 ANI 可单独导入本地存储', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(DeskoraApp.desktop(library: library));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('鼠标指针')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('view-2')), findsOneWidget);

    await tester.runAsync(() async {
      final cur = ByteData(70)
        ..setUint16(2, 2, Endian.little)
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
      final curBytes = cur.buffer.asUint8List();
      final curFile = await File('${temp.path}/pointer.cur')
          .writeAsBytes(curBytes);
      final ani = ByteData(146)
        ..setUint32(0, 0x52494646) // RIFF
        ..setUint32(4, 138, Endian.little)
        ..setUint32(8, 0x41434f4e) // ACON
        ..setUint32(12, 0x616e6968) // anih
        ..setUint32(16, 36, Endian.little)
        ..setUint32(20, 36, Endian.little)
        ..setUint32(24, 1, Endian.little)
        ..setUint32(28, 1, Endian.little)
        ..setUint32(48, 6, Endian.little)
        ..setUint32(52, 1, Endian.little)
        ..setUint32(56, 0x4c495354) // LIST
        ..setUint32(60, 82, Endian.little)
        ..setUint32(64, 0x6672616d) // fram
        ..setUint32(68, 0x69636f6e) // icon
        ..setUint32(72, 70, Endian.little);
      final aniBytes = ani.buffer.asUint8List()..setRange(76, 146, curBytes);
      final aniFile = await File('${temp.path}/animated.ani')
          .writeAsBytes(aniBytes);
      final results = await importPaths(library, [curFile.path, aniFile.path]);
      expect(results.map((result) => result.status), [
        ImportStatus.success,
        ImportStatus.success,
      ]);
      expect(await library.search(kind: 'cursor'), hasLength(2));
    });
  });

  test('新版输入法模块报告不支持且不建立皮肤版本', () async {
    final archive = Archive()
      ..addFile(
        ArchiveFile.string(
          'manifest.json',
          '{"version":1,"kind":"ime","name":"新版皮肤","files":[],'
              '"modules":[{"id":"ime","version":2,"config":{},"requires":[]}]}',
        ),
      );
    final file = await File('${temp.path}/newer.imeskin')
        .writeAsBytes(ZipEncoder().encode(archive));
    final results = await importPaths(library, [
      file.path,
    ], onBundle: (file) => importSkin(file, library));
    expect(results.single.status, ImportStatus.unsupported);
    expect(results.single.detail, contains('版本 2'));
    expect(await library.versions('ime'), isEmpty);
  });
}
