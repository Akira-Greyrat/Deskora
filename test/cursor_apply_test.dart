import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:deskora/main.dart';
import 'package:deskora/cursor/grid.dart';
import 'package:deskora/cursor/shelf.dart';
import 'package:deskora/shell/workspace.dart';
import 'package:path/path.dart' as p;
import 'package:deskora/apply/coordinator.dart';
import 'package:deskora/apply/journal.dart';
import 'package:deskora/apply/module.dart';
import 'package:deskora/apply/planner.dart';
import 'package:deskora/apply/runtime.dart';
import 'package:deskora/cursor/cursor_module.dart';
import 'package:deskora/cursor/decode.dart';

import 'package:deskora/library/store.dart';
import 'package:deskora/packages/format.dart';
import 'package:deskora/windows/cursor_host.dart';

import 'cursor_preview_test.dart' show ani, cur;

// Wait for verification and journal writes, not just the registry refresh.
class TrackedCoordinator extends Coordinator {
  TrackedCoordinator(super.journal);
  Future<Result>? pending;
  @override
  Future<Result> apply(Plan plan) => pending = super.apply(plan);
  @override
  Future<Result> revert(
    String id,
    Set<String> modules, {
    Set<String> overwrite = const {},
    Map<String, String>? reviewed,
  }) => pending = super.revert(
    id,
    modules,
    overwrite: overwrite,
    reviewed: reviewed,
  );
}

class FakeCursors implements CursorSettings {
  final values = <String, CursorValue>{};
  int reloads = 0;
  bool failReload = false;

  @override
  Map<String, CursorValue?> read(Set<String> names) => {
    for (final name in names) name: values[name],
  };

  @override
  void write(Map<String, CursorValue?> replacements) {
    for (final entry in replacements.entries) {
      if (entry.value case final value?) {
        values[entry.key] = value;
      } else {
        values.remove(entry.key);
      }
    }
  }

  @override
  void reload() {
    if (failReload) {
      failReload = false;
      throw StateError('模拟刷新失败');
    }
    reloads++;
  }

  @override
  String resolvePath(CursorValue value) => value.text;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;
  late Library library;
  late FakeCursors settings;
  late Coordinator coordinator;
  late File original;
  late CursorValue originalArrow;
  final originalWait = CursorValue.string('');
  final originalScheme = CursorValue.string('原方案');
  final originalBytes = cur([(size: 8, x: 3, y: 4)]);

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('deskora-cursor-test-');
    addTearDown(() => temp.delete(recursive: true));
    library = await Library.open(Directory(p.join(temp.path, 'library')));
    addTearDown(library.close);
    original = await File(p.join(temp.path, 'original.cur'))
        .writeAsBytes(originalBytes);
    originalArrow = CursorValue.string(original.path);
    settings = FakeCursors()
      ..values.addAll({
        'Arrow': originalArrow,
        'Wait': originalWait,
        '': originalScheme,
        'Scheme Source': CursorValue.dword(2),
      });
    coordinator = Coordinator(
      Journal(
        library,
        Host(
          platform: CursorHost(library, settings),
          library: library,
          modules: {'cursor': CursorModule.new},
        ),
      ),
    );
  });

  Future<String> ingest(String name, List<int> bytes) async {
    final download = await File(p.join(temp.path, name)).writeAsBytes(bytes);
    final id = await library.ingest(download);
    await download.rename('${download.path}.moved');
    return id;
  }

  Plan planFor(Map<String, String> roles) => prepare(
    Bundle(
      kind: 'scheme',
      name: '测试',
      modules: {
        'cursor': {'roles': roles},
      },
      assets: roles.values.toSet(),
    ),
    {'cursor'},
    coordinator.host,
  );

  Future<String> apply(Map<String, String> roles) async {
    final result = await coordinator.apply(planFor(roles));
    expect(result.status, 'verified');
    return result.id!;
  }

  test('R4 缺项与连续还原', () async {
    final a = await ingest('a.cur', cur([(size: 8, x: 1, y: 2)]));
    final b = await ingest('b.cur', cur([(size: 8, x: 5, y: 6)]));
    final animation = await ingest('busy.ani', ani([0, 1, 0]));
    final first = await apply({'Arrow': a, 'Hand': animation});
    final arrowA = settings.values['Arrow']!.text;
    expect(arrowA, endsWith('$a.cur'));
    expect(decodeCursor(await File(arrowA).readAsBytes()).single.x, 1);
    expect(
      decodeCursor(await File(settings.values['Hand']!.text).readAsBytes())
          .length,
      3,
    );
    final second = await apply({'Arrow': b});
    expect(settings.values['Wait']!.text, originalWait.text);
    expect((await coordinator.revert(first, {'cursor'})).conflicts, isNotEmpty);
    expect((await coordinator.revert(second, {'cursor'})).status, 'restored');
    expect(settings.values['Arrow']!.text, arrowA);
    expect(decodeCursor(await File(arrowA).readAsBytes()).single.y, 2);
    expect((await coordinator.revert(first, {'cursor'})).status, 'restored');
    expect(settings.values['Arrow']!.text, originalArrow.text);
    expect(settings.values['']!.text, originalScheme.text);
    expect(settings.values['Scheme Source']!.bytes, [2, 0, 0, 0]);
    expect(settings.values, isNot(contains('Hand')));
    expect(await original.readAsBytes(), originalBytes);
    expect(settings.reloads, 4);
  });

  test('原路径被其他内容占用时报告冲突', () async {
    final a = await ingest('a.cur', cur([(size: 8, x: 1, y: 2)]));
    final tx = await apply({'Arrow': a});
    final occupied = cur([(size: 8, x: 7, y: 7)]);
    await original.writeAsBytes(occupied);
    final result = await coordinator.revert(tx, {'cursor'});
    expect(result.status, 'partial');
    expect(result.conflicts, {CursorModule.targetId});
    expect(await original.readAsBytes(), occupied);
    expect(settings.values['Arrow']!.text, endsWith('$a.cur'));
  });

  test('确认冲突后可从已校验副本恢复缺失的原文件', () async {
    final a = await ingest('a.cur', cur([(size: 8, x: 1, y: 2)]));
    final tx = await apply({'Arrow': a});
    await original.delete();
    final conflict = await coordinator.revert(tx, {'cursor'});
    expect(conflict.conflicts, {CursorModule.targetId});
    final restored = await coordinator.revert(
      tx,
      {'cursor'},
      overwrite: conflict.conflicts,
      reviewed: conflict.details,
    );
    expect(restored.status, 'restored');
    expect(await original.readAsBytes(), originalBytes);
    expect(settings.values['Arrow']!.text, originalArrow.text);
  });

  test('备份并还原在新方案中被其他角色复用的原文件', () async {
    final arrowBytes = cur([(size: 8, x: 1, y: 2)]);
    final a = await ingest('a.cur', arrowBytes);
    final b = await ingest('b.cur', cur([(size: 8, x: 5, y: 6)]));
    final first = await apply({'Arrow': a});
    final reused = File(settings.values['Arrow']!.text);
    final second = await apply({'Arrow': b, 'Hand': a});
    expect(settings.values['Hand']!.text, reused.path);
    final record = await coordinator.journal.load(second);
    expect(
      await File(record.steps.single.before.files[reused.path]!).readAsBytes(),
      arrowBytes,
    );
    await reused.delete();
    final conflict = await coordinator.revert(second, {'cursor'});
    expect(conflict.conflicts, {CursorModule.targetId});
    final restored = await coordinator.revert(
      second,
      {'cursor'},
      overwrite: conflict.conflicts,
      reviewed: conflict.details,
    );
    expect(restored.status, 'restored');
    expect(settings.values['Arrow']!.text, reused.path);
    expect(settings.values, isNot(contains('Hand')));
    expect(await reused.readAsBytes(), arrowBytes);
    expect((await coordinator.revert(first, {'cursor'})).status, 'restored');
  });

  test('再次应用同一方案时仍备份当前指针文件', () async {
    final bytes = cur([(size: 8, x: 1, y: 2)]);
    final id = await ingest('same.cur', bytes);
    final first = await apply({'Arrow': id});
    final second = await apply({'Arrow': id});
    final record = await coordinator.journal.load(second);
    final path = settings.values['Arrow']!.text;
    final backup = record.steps.single.before.files[path]!;
    expect(await File(backup).readAsBytes(), bytes);
    expect((await coordinator.revert(second, {'cursor'})).status, 'restored');
    expect(settings.values['Arrow']!.text, path);
    expect((await coordinator.revert(first, {'cursor'})).status, 'restored');
    expect(settings.values['Arrow']!.text, originalArrow.text);
  });

  test('桌面入口识别模块但预检禁止实机应用', () async {
    coordinator = desktopCoordinator(library);
    final id = await ingest('a.cur', cur([(size: 8, x: 1, y: 2)]));
    final plan = planFor({'Arrow': id});
    expect(plan.steps, isEmpty);
    expect(plan.manual.single.reason, ManualReason.unverified);
    expect(
      await Directory(p.join(library.active.path, 'cursors')).exists(),
      false,
    );
  });

  test('套件尺寸和旧值共同备份，还原时删除原本不存在的注册表项', () async {
    final asset = await ingest('Arrow.cur', cur([(size: 8, x: 2, y: 4)]));
    Plan sized(int size) => prepare(
      Bundle(
        kind: 'scheme',
        name: '自定义',
        modules: {
          'cursor': {
            'roles': {'Arrow': asset},
            'size': size,
          },
        },
        assets: {asset},
      ),
      {'cursor'},
      coordinator.host,
    );
    expect(sized(33).canApply, isFalse);
    for (final previous in [null, 48]) {
      if (previous != null) {
        settings.values['CursorBaseSize'] = CursorValue.dword(previous);
      }
      final done = await coordinator.apply(sized(96));
      expect(done.status, 'verified');
      expect(settings.values['CursorBaseSize']!.bytes, [96, 0, 0, 0]);
      expect(
        (await coordinator.revert(done.id!, {'cursor'})).status,
        'restored',
      );
      expect(settings.values['Arrow']!.text, originalArrow.text);
      expect(
        settings.values['CursorBaseSize']?.bytes,
        previous == null ? null : [48, 0, 0, 0],
      );
    }
  });

  test('指针 ZIP 可将封面、尺寸和多个角色带入新库', () async {
    final folder = await temp.createTemp('suite');
    await File(p.join(folder.path, '01_Arrow.cur'))
        .writeAsBytes(cur([(size: 8, x: 1, y: 3)]));
    await File(p.join(folder.path, '02_Help.cur'))
        .writeAsBytes(cur([(size: 8, x: 2, y: 4)]));
    await File('assets/deskora.png').copy(p.join(folder.path, '套件预览.png'));
    final raw = await importCursorSet(library, folder.path);
    expect(raw.cover, isNotNull);
    final set = CursorSet(
      '星湾',
      raw.assets,
      raw.roles,
      {},
      cover: raw.cover,
      size: 80,
    );
    final version = await set.save(library);
    final copy = await openCursorSet(library, version, set.name);
    final zip = File(p.join(temp.path, 'export.zip'));
    await exportCursorSet(library, copy, zip);
    final other = await Library.open(await temp.createTemp('second'));
    addTearDown(other.close);
    final restored = await importCursorSet(other, zip.path);
    expect(restored.name, '星湾');
    expect(restored.roles.keys, containsAll(['Arrow', 'Help']));
    expect(restored.config, set.config);
    expect(other.resolve(restored.cover!).existsSync(), true);
    await expectLater(
      exportCursorSet(library, copy, zip),
      throwsFormatException,
    );
  });

  testWidgets('收放两侧栏时套件卡片保持尺寸，窄窗口允许单列缩小', (tester) async {
    tester.view.physicalSize = const Size(1520, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final id = (await tester.runAsync(() => ingest('a.cur', originalBytes)))!;
    await tester.pumpWidget(
      DeskoraApp(
        home: Workspace(
          settings: const Text('设置'),
          child: SuiteShelf(
            library: library,
            rows: [
              for (var i = 0; i < 4; i++)
                SuiteInfo(i, '套件$i', {'Arrow': id}, null, null),
            ],
            mode: 1,
            open: (_) {},
            export: (_) {},
            remove: (_) {},
            pickFolder: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Rect tile(int i) => tester.getRect(find.byKey(ValueKey('suite-$i')));
    final original = tile(0).size;
    expect(tile(1).left - tile(0).right, 16);
    expect(tile(3).top, greaterThan(tile(0).top));
    for (final label in ['收起导航', '收起设置', '展开设置', '展开导航']) {
      await tester.tap(find.bySemanticsLabel(label));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      expect(tile(0).size, original);
      await tester.pumpAndSettle();
      expect(tile(0).size, original);
      if (label == '收起设置') expect(tile(3).top, tile(0).top);
    }
    tester.view.physicalSize = const Size(520, 900);
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('展开导航'));
    await tester.pumpAndSettle();
    expect(tile(0).width, lessThan(original.width));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('从详情页调整大小、套用并还原后可返回三种套件视图', (tester) async {
    tester.view.physicalSize = const Size(1440, 980);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final tracked = TrackedCoordinator(coordinator.journal);
    late CursorSet suite;
    await tester.runAsync(() async {
      final file = await File(p.join(temp.path, 'Arrow.cur'))
          .writeAsBytes(cur([(size: 8, x: 2, y: 4)]));
      suite = await importCursorSet(library, file.path);
      await suite.save(library);
    });
    await tester.pumpWidget(
      DeskoraApp(
        home: CursorEditor(
          library: library,
          initial: suite,
          onNavigate: (_) {},
          coordinator: tracked,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('保持系统大小'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('64 px').last);
    await tester.pumpAndSettle();
    Future<void> operation(String text) async {
      await tester.ensureVisible(find.text(text));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        tracked.pending = null;
        await tester.tap(find.text(text));
        final result = await tracked.pending!.timeout(
          const Duration(seconds: 45),
        );
        expect(result.status, text == '一键套用' ? 'verified' : 'restored');
      });
      await tester.pumpAndSettle();
    }

    await operation('一键套用');
    expect(find.textContaining('已套用到 Windows'), findsOneWidget);
    expect(settings.values['CursorBaseSize']?.bytes, [64, 0, 0, 0]);
    await operation('还原上次设置');
    expect(settings.values['CursorBaseSize'], isNull);
    expect(settings.values['Arrow']?.text, originalArrow.text);
    await tester.tap(find.text('返回套件'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('舍弃'));
    await tester.pumpAndSettle();
    for (final i in [0, 1, 2]) {
      await tester.tap(find.byKey(ValueKey('view-$i')));
      await tester.pumpAndSettle();
      expect(find.text('Arrow'), findsOneWidget);
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('三种视图都可定位及删除套件，取消不影响文件', (tester) async {
    tester.view.physicalSize = const Size(1440, 980);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late File arrow, wait;
    await tester.runAsync(() async {
      final a = await ingest('a.cur', originalBytes);
      final b = await ingest('wait.ani', ani([0, 1]));
      arrow = library.resolve(a);
      wait = library.resolve(b);
      await library.save(
        'cursor',
        '星空',
        {
          'roles': {'Arrow': a, 'Help': a, 'Wait': b},
        },
        {a, b},
      );
    });
    const channel = MethodChannel('deskora/window');
    final messenger = tester.binding.defaultBinaryMessenger;
    final locations = <List<Object?>>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'revealFiles') {
        locations.add(call.arguments as List<Object?>);
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      DeskoraApp.desktop(library: library, startWithCursors: true),
    );
    await tester.pumpAndSettle();
    for (final mode in [0, 1, 2]) {
      await tester.tap(find.byKey(ValueKey('view-$mode')));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('打开文件所在位置'));
      await tester.pumpAndSettle();
      expect(locations.last, unorderedEquals([arrow.path, wait.path]));
      await tester.tap(find.bySemanticsLabel('删除套件'));
      await tester.pumpAndSettle();
      expect(find.text('删除套件？'), findsOneWidget);
      if (mode != 2) {
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(arrow.existsSync(), isTrue);
        expect(find.text('星空'), findsOneWidget);
      }
    }
    await tester.tap(find.text('删除'));
    for (var i = 0; i < 100 && find.text('星空').evaluate().isNotEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await tester.pumpAndSettle();
    expect(find.text('导入第一套鼠标指针'), findsOneWidget);
    expect(arrow.existsSync(), isFalse);
    expect(wait.existsSync(), isFalse);
  });

  test('删除已套用的套件后仍能还原系统指针', () async {
    final a = await ingest('a.cur', originalBytes);
    final roles = {'Arrow': a};
    final version = await library.save('cursor', '海岸', {'roles': roles}, {a});
    final transaction = await apply(roles);
    await library.removeCursorSuite(version, []);
    expect(await SuiteInfo.list(library), isEmpty);
    expect(File(settings.values['Arrow']!.text).existsSync(), isTrue);
    expect(
      (await coordinator.revert(transaction, {'cursor'})).status,
      'restored',
    );
    expect(settings.values['Arrow']!.text, originalArrow.text);
  });

  test('删除旧方案派生的套件不会删除原方案或暴露相同副本', () async {
    final id = await ingest('a.cur', originalBytes);
    final config = {
      'modules': {
        'cursor': {
          'roles': {'Arrow': id},
        },
      },
    };
    await library.save('scheme', '春', config, {id});
    await library.save('scheme', '夏', config, {id});
    final suite = (await SuiteInfo.list(library)).single;
    await library.removeCursorSuite(suite.id, suite.schemeCopies);
    expect(await SuiteInfo.list(library), isEmpty);
    expect(await library.versions('scheme'), hasLength(2));
    expect(library.resolve(id).existsSync(), isTrue);
    await library.save('scheme', '秋', config, {id});
    expect((await SuiteInfo.list(library)).single.name, '秋');
  });

  test('删除一个套件只清理它独占的指针', () async {
    final arrow = await ingest('a.cur', originalBytes);
    final help = await ingest('help.cur', cur([(size: 8, x: 2, y: 3)]));
    final shared = await library.save(
      'cursor',
      '保留',
      {
        'roles': {'Arrow': arrow},
      },
      {arrow},
    );
    final removed = await library.save(
      'cursor',
      '删除',
      {
        'roles': {'Arrow': arrow, 'Help': help},
      },
      {arrow, help},
    );
    await library.removeCursorSuite(removed, []);
    expect((await SuiteInfo.list(library)).single.id, shared);
    expect(library.resolve(arrow).existsSync(), isTrue);
    expect(() => library.resolve(help), throwsArgumentError);
  });

  test('旧桌面方案中的套件可打开，单独保存后不重复列出', () async {
    final id = await ingest('Arrow.cur', cur([(size: 8, x: 1, y: 3)]));
    final config = {
      'roles': {'Arrow': id},
    };
    final version = await library.save(
      'scheme',
      '海岸',
      {
        'modules': {'cursor': config},
      },
      {id},
    );
    expect((await SuiteInfo.list(library)).single.id, version);
    final set = await openCursorSet(library, version, '海岸');
    expect(set.roles, config['roles']);
    final saved = await set.save(library);
    expect((await SuiteInfo.list(library)).single.id, saved);
    final suite = (await SuiteInfo.list(library)).single;
    await library.removeCursorSuite(suite.id, suite.schemeCopies);
    expect(await SuiteInfo.list(library), isEmpty);
    expect((await library.versions('scheme')).single['id'], version);
    expect(
      (await openCursorSet(library, version, '海岸')).roles,
      config['roles'],
    );
    await set.save(library);
    expect(await SuiteInfo.list(library), hasLength(1));
  });

  test('刷新失败时恢复所触及的注册表值', () async {
    final a = await ingest('a.cur', cur([(size: 8, x: 1, y: 2)]));
    settings.failReload = true;
    final result = await coordinator.apply(planFor({'Arrow': a}));
    expect(result.status, 'rolledBack');
    expect(settings.values['Arrow']!.text, originalArrow.text);
    expect(settings.values['']!.text, originalScheme.text);
  });

  test('拒绝未知角色和失效的资源', () async {
    final a = await ingest('a.cur', cur([(size: 8, x: 1, y: 2)]));
    expect(
      planFor({'Unknown': a}).manual.single.reason,
      ManualReason.invalidConfig,
    );
    await library.resolve(a).writeAsBytes(cur([(size: 8, x: 0, y: 0)]));
    expect(
      planFor({'Arrow': a}).manual.single.reason,
      ManualReason.invalidConfig,
    );
  });
}
