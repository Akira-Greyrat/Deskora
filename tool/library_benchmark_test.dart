import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:deskora/library/import_view.dart';
import 'package:deskora/library/store.dart';
import 'package:deskora/main.dart';

// Run explicitly with flutter test tool/library_benchmark_test.dart -r expanded.
// Only measures the widget path against a synthetic SQLite index, not decoding.
void main() {
  const count = int.fromEnvironment('ROWS', defaultValue: 1500);
  testWidgets('资源库首次显示和连续查询', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(tester.view.reset);
    late Library lib;
    late Directory temp;
    await tester.runAsync(() async {
      temp = await Directory.systemTemp.createTemp('deskora-index-');
      lib = await Library.open(temp);
      final db = sqlite3.open(p.join(temp.path, 'library.sqlite'));
      try {
        db.execute('BEGIN');
        for (var i = 0; i < count; i++) {
          final id = i.toRadixString(16).padLeft(64, '0');
          db.execute("INSERT INTO resources VALUES(?,'sound','wav',1024)", [
            id,
          ]);
          db.execute('INSERT INTO resource_names VALUES(?,?)', [
            id,
            '海风${i.toString().padLeft(5, '0')}.wav',
          ]);
        }
        db.execute('COMMIT');
      } finally {
        db.close();
      }
    });
    addTearDown(() async {
      lib.close();
      await temp.delete(recursive: true);
    });
    await tester.pumpWidget(const DeskoraApp(home: Scaffold()));
    await tester.pumpAndSettle();
    final rss = ProcessInfo.currentRss;
    final watch = Stopwatch()..start();
    await tester.pumpWidget(
      DeskoraApp(
        home: Scaffold(body: ImportView(library: lib)),
      ),
    );
    await tester.pumpAndSettle();
    watch.stop();
    final initial = watch.elapsedMicroseconds;
    final delta = ProcessInfo.currentRss - rss;
    expect(find.text('海风00000.wav'), findsOneWidget);
    final rows = find
        .byWidgetPredicate(
          (w) =>
              w.key is ValueKey &&
              (w.key as ValueKey).value.toString().length == 64,
          skipOffstage: false,
        )
        .evaluate()
        .length;
    final durations = <int>[];
    for (final value in ['海', '海风0', '海风00', '海风00001', '海风', '风', '']) {
      watch
        ..reset()
        ..start();
      await tester.enterText(find.byType(TextField).first, value);
      await tester.pumpAndSettle();
      if (value == '海风00001') expect(find.text('海风00001.wav'), findsOneWidget);
      watch.stop();
      durations.add(watch.elapsedMicroseconds);
    }
    durations.sort();
    // ignore: avoid_print
    print(
      'LIB rows=$count widgets=$rows initialUs=$initial rssDelta=$delta medianQueryUs=${durations[3]} queryUs=$durations',
    );
  });
}
