import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:deskora/library/import_view.dart';
import 'package:deskora/library/store.dart';
import 'package:deskora/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Library lib;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('deskora-catalog-');
    lib = await Library.open(root);
    final db = sqlite3.open(p.join(root.path, 'library.sqlite'));
    try {
      db.execute('BEGIN');
      for (var i = 0; i < 300; i++) {
        final id = i.toString().padLeft(64, '0');
        db.execute("INSERT INTO resources VALUES(?,'sound','wav',1024)", [id]);
        db.execute('INSERT INTO resource_names VALUES(?,?)', [
          id,
          '海风${i.toString().padLeft(3, '0')}.wav',
        ]);
      }
      db.execute('INSERT INTO resource_names VALUES(?,?)', [
        '0' * 64,
        '雨后.WAV',
      ]);
      db.execute('COMMIT');
    } finally {
      db.close();
    }
  });
  tearDown(() async {
    lib.close();
    await root.delete(recursive: true);
  });
  testWidgets('后台导入排序靠前的新资源时，视口位置和正在浏览的行保持不变', (t) async {
    final session = ImportSession();
    addTearDown(session.dispose);
    await t.pumpWidget(
      DeskoraApp(
        home: Scaffold(
          body: ImportView(library: lib, session: session),
        ),
      ),
    );
    await t.pumpAndSettle();
    final scroll = t.widget<ListView>(find.byType(ListView)).controller!;
    scroll.jumpTo(2500);
    await t.pumpAndSettle();
    final row = find.byType(ListTile).hitTestable().first;
    final key = t.widget(row).key!;
    final position = t.getCenter(row);
    await t.runAsync(() async {
      final source = await File('assets/coast.jpg')
          .copy(p.join(root.path, '000.jpg'));
      await session.start(lib, () async => [source.path]);
    });
    await t.pumpAndSettle();
    expect(session.success, 1);
    expect(find.text('301 项资源'), findsOneWidget);
    expect(scroll.offset, 2500);
    expect(t.getCenter(find.byKey(key)), position);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('列表按需构建，搜索别名、收藏与清空筛选', (t) async {
    await t.pumpWidget(
      DeskoraApp(
        home: Scaffold(body: ImportView(library: lib)),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('300 项资源'), findsOneWidget);
    await t.tap(find.bySemanticsLabel('切换到网格'));
    await t.pumpAndSettle();
    expect(find.byType(GridView), findsOneWidget);
    await t.tap(find.bySemanticsLabel('切换到列表'));
    await t.pumpAndSettle();
    expect(
      find.byType(ListTile, skipOffstage: false).evaluate().length,
      lessThan(30),
    );
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyF);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
    expect(
      t
          .widget<TextField>(find.byKey(const ValueKey('resource-search')))
          .focusNode!
          .hasFocus,
      isTrue,
    );
    await t.enterText(find.byKey(const ValueKey('resource-search')), '雨后.wav');
    await t.pumpAndSettle();
    expect(find.text('1 项资源'), findsOneWidget);
    await t.tap(find.text('雨后.WAV'));
    await t.pumpAndSettle();
    expect(find.text('试听'), findsOneWidget);
    await t.tap(find.text('关闭'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('收藏'));
    await t.pumpAndSettle();
    expect(await lib.search(favoritesOnly: true), hasLength(1));
    await t.tap(find.byTooltip('清空搜索'));
    await t.pumpAndSettle();
    expect(find.text('300 项资源'), findsOneWidget);
    await t.enterText(find.byKey(const ValueKey('resource-search')), '不存在');
    await t.pumpAndSettle();
    await t.tap(find.text('清除筛选'));
    await t.pumpAndSettle();
    expect(find.text('300 项资源'), findsOneWidget);
    await t.pumpWidget(
      DeskoraApp(
        home: Scaffold(
          body: ImportView(
            key: const ValueKey('cached'),
            library: lib,
            initialFavoritesOnly: true,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('1 项资源'), findsOneWidget);
    await t.tap(find.byTooltip('取消收藏'));
    await t.pumpAndSettle();
    expect(find.text('0 项资源'), findsOneWidget);
    expect(await lib.search(favoritesOnly: true), isEmpty);
  });
}
