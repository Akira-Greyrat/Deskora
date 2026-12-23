import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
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
