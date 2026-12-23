import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:deskora/icons/editor.dart';
import 'package:deskora/wallpaper/editor.dart';
import 'package:deskora/library/store.dart';
import 'package:deskora/main.dart';

// Measures first layout only. Repeated file contents under unique IDs exercise
// actual file reads without pulling in a user's own library or desktop state.
void main() {
  const count = int.fromEnvironment('ROWS', defaultValue: 300);
  for (final isIcon in [true, false]) {
    final kind = isIcon ? 'icon' : 'image';
    final ext = isIcon ? 'ico' : 'jpg';
    testWidgets('首屏 $kind', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(1440, 960);
      addTearDown(t.view.reset);
      late Directory dir;
      late Library lib;
      await t.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('deskora-gallery-');
        lib = await Library.open(dir);
        final db = sqlite3.open(p.join(dir.path, 'library.sqlite'));
        final source = File(
          isIcon ? 'windows/runner/resources/app_icon.ico' : 'assets/coast.jpg',
        );
        final size = source.lengthSync();
        try {
          db.execute('BEGIN');
          for (var i = 0; i < count; i++) {
            final id = i.toRadixString(16).padLeft(64, '0');
            db.execute('INSERT INTO resources VALUES(?,?,?,?)', [
              id,
              kind,
              ext,
              size,
            ]);
            db.execute('INSERT INTO resource_names VALUES(?,?)', [
              id,
              '样本${i.toString().padLeft(5, "0")}.$ext',
            ]);
            source.copySync(p.join(lib.assets.path, '$id.$ext'));
          }
          db.execute('COMMIT');
        } finally {
          db.close();
        }
      });
      addTearDown(() async {
        lib.close();
        for (var attempt = 0; ; attempt++) {
          try {
            await dir.delete(recursive: true);
            break;
          } on FileSystemException catch (e) {
            if (attempt >= 10 || e.osError?.errorCode != 32) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 40));
          }
        }
      });
      await t.pumpWidget(const DeskoraApp(home: Scaffold()));
      await t.pumpAndSettle();
      final watch = Stopwatch()..start();
      await t.pumpWidget(
        DeskoraApp(
          home: isIcon
              ? IconEditor(library: lib, coordinator: null, onNavigate: (_) {})
              : WallpaperEditor(
                  library: lib,
                  coordinator: null,
                  onNavigate: (_) {},
                ),
        ),
      );
      await t.pumpAndSettle();
      watch.stop();
      final items = find
          .textContaining('样本', skipOffstage: false)
          .evaluate()
          .length;
      expect(find.text('样本00000.$ext'), findsOneWidget);
      // ignore: avoid_print
      print(
        'GALLERY kind=$kind rows=$count mounted=$items layoutUs=${watch.elapsedMicroseconds}',
      );
      if (count >= 100) expect(items, lessThan(60));
      final last = '样本${(count - 1).toString().padLeft(5, "0")}.$ext';
      final position = Scrollable.of(t.element(find.text('样本00000.$ext')))
          .position;
      for (final fraction in [0.7, 0.2, 1.0, 1.0]) {
        position.jumpTo(position.maxScrollExtent * fraction);
        await t.pump();
      }
      await t.pumpAndSettle();
      expect(find.text(last), findsOneWidget);
      await t.ensureVisible(find.text(last));
      await t.tap(find.text(last));
      await t.pump();
      if (isIcon) {
        final result = find.descendant(
          of: find.byKey(const ValueKey('slot-system')),
          matching: find.byType(Image),
        );
        position.jumpTo(0);
        for (var i = 0; i < 150 && result.evaluate().isEmpty; i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await t.pump(const Duration(milliseconds: 20));
        }
        expect(result, findsOneWidget);
      }
      await t.pumpAndSettle();
      await t.tap(find.text(isIcon ? '保存图标' : '保存壁纸'));
      await t.pumpAndSettle();
      final version = (await lib.versions(isIcon ? 'icons' : 'wallpaper'))
          .single;
      final data = await lib.loadVersion(version['id'] as int);
      final selected =
          (data[isIcon ? 'targets' : 'images'] as Map).values.single;
      expect(selected, (count - 1).toRadixString(16).padLeft(64, '0'));
      await t.pumpWidget(const SizedBox());
      // Let the last in-flight thumbnail read release its Windows file handle.
      for (var i = 0; i < 5; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await t.pump();
      }
    });
  }
}
