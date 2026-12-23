import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:deskora/library/import_view.dart';
import 'package:deskora/library/store.dart';
import 'package:deskora/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Library lib;
  late List<String> paths;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('deskora-batch-');
    lib = await Library.open(Directory(p.join(root.path, 'library')));
    final folder = await Directory(p.join(root.path, 'source', 'nested'))
        .create(recursive: true);
    paths = [for (var i = 0; i < 4; i++) p.join(folder.path, '样本$i.imeskin')];
    for (final path in paths) {
      await File(path).writeAsString('placeholder');
    }
  });
  tearDown(() async {
    lib.close();
    await root.delete(recursive: true);
  });
  test('停止时保留当前完整文件，中断目录遍历，不插入空文件夹记录', () async {
    final job = ImportSession();
    addTearDown(job.dispose);
    final source = await File('assets/coast.jpg')
        .copy(p.join(root.path, 'current.jpg'));
    await job.start(
      lib,
      () async => [p.join(root.path, 'source'), ...paths],
      onBundle: (file) async {
        expect(job.shouldOpen(file), isFalse);
        job.cancel();
        await lib.ingest(source);
        return ImportResult(p.basename(file.path), ImportStatus.success);
      },
    );
    expect(job.stopped, isTrue);
    expect(job.success, 1);
    expect(job.results, hasLength(1));
    expect((await lib.search()).single['name'], 'current.jpg');
    expect(
      lib.staging.listSync().where((f) => p.basename(f.path) != '.lock'),
      isEmpty,
    );
    await job.start(
      lib,
      () async => [paths.first],
      onBundle: (file) async {
        expect(job.shouldOpen(file), isTrue);
        return const ImportResult('one', ImportStatus.success);
      },
    );
    expect(job.stopped, isFalse);
    expect(job.results.single.name, 'one');
    await job.start(lib, () async => []);
    expect(job.results.single.name, 'one');
  });
  test('异常保留部分结果，后续批次可正常启动', () async {
    final job = ImportSession();
    addTearDown(job.dispose);
    await job.start(
      lib,
      () async => paths,
      onBundle: (file) async {
        if (file.path == paths[1]) throw Exception('disk');
        return const ImportResult('one', ImportStatus.success);
      },
    );
    expect(job.results.single.name, 'one');
    expect(job.failure, isNotNull);
    expect(job.busy, isFalse);
    await job.start(
      lib,
      () async => paths,
      onBundle: (file) async => throw const FormatException(),
    );
    expect(job.failure, isNull);
    expect(job.success, 0);
    expect(job.results, hasLength(4));
  });
  testWidgets('混合结果首先展示未导入文件，可以切回全部', (t) async {
    final session = ImportSession();
    addTearDown(session.dispose);
    await t.runAsync(
      () => session.start(
        lib,
        () async => paths,
        onBundle: (file) async => ImportResult(
          p.basename(file.path),
          file.path == paths.last ? ImportStatus.corrupt : ImportStatus.success,
        ),
      ),
    );
    await t.pumpWidget(
      DeskoraApp(
        home: Scaffold(
          body: ImportView(library: lib, session: session),
        ),
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('3 / 4 项导入成功'));
    await t.pumpAndSettle();
    expect(find.text('样本3.imeskin'), findsOneWidget);
    expect(find.text('文件损坏'), findsOneWidget);
    expect(find.text('样本0.imeskin'), findsNothing);
    await t.tap(find.text('全部 4'));
    await t.pumpAndSettle();
    expect(find.text('样本0.imeskin'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
  testWidgets('切换页面后保持同一导入任务，停止后可查看结果', (t) async {
    t.view.physicalSize = const Size(780, 580);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    t.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
    await t.pumpWidget(DeskoraApp.desktop(library: lib));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('资源库')));
    await t.pumpAndSettle();
    final session = t.widget<ImportView>(find.byType(ImportView)).session!;
    late Completer<void> release;
    late Future<void> task;
    await t.runAsync(() async {
      release = Completer<void>();
      final started = Completer<void>();
      task = session.start(
        lib,
        () async => paths,
        onBundle: (file) async {
          started.complete();
          await release.future;
          return const ImportResult('first', ImportStatus.success);
        },
      );
      await started.future.timeout(const Duration(seconds: 4));
    });
    await t.pump();
    expect(find.textContaining('样本0.imeskin'), findsOneWidget);
    expect(find.text('已处理 0 / 4 项  ·  成功 0 项'), findsOneWidget);
    await session.start(lib, () async => throw StateError('重复导入'));
    for (final label in ['还原记录', '我的收藏']) {
      await t.ensureVisible(find.byKey(ValueKey(label)));
      await t.pump();
      await t.tap(find.byKey(ValueKey(label)));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
    }
    expect(find.text('停止导入'), findsOneWidget);
    await t.tap(find.text('停止导入'));
    await t.pump();
    expect(find.text('正在停止'), findsOneWidget);
    await t.runAsync(() async {
      release.complete();
      await task;
    });
    await t.pumpAndSettle();
    expect(session.results, hasLength(1));
    await t.tap(find.textContaining('1 / 1 项导入成功'));
    await t.pumpAndSettle();
    expect(find.text('first'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
