import 'package:crypto/crypto.dart';

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Scaffold;
import 'package:deskora/apply/history_view.dart';
import 'package:deskora/main.dart';
import 'package:deskora/apply/coordinator.dart';
import 'package:deskora/apply/module.dart';
import 'package:deskora/apply/planner.dart';
import 'package:deskora/apply/journal.dart';
import 'package:deskora/library/store.dart';

class Fake implements PlatformAdapter {
  final values = <String, Object?>{};
  final restored = <String>[];
  final refs = <String, Map<String, String>>{};
  bool fail = false;
  int writes = 0;
  String? bad;
  int checks = 0;
  bool failFinal = false;
  void Function(Target)? afterWrite;
  @override
  Future<Snap> capture(Target t) async => Snap(
    exists: values.containsKey(t.id),
    content: values[t.id],
    files: refs[t.id] ?? {},
  );
  @override
  Future<void> write(Target t) async {
    writes++;
    values[t.id] = t.desired;
    afterWrite?.call(t);
  }

  @override
  Future<bool> verify(Target t) async =>
      !(failFinal && ++checks == 3) && t.id != bad && values[t.id] == t.desired;
  @override
  Future<void> restore(Target t, Snap before) async {
    if (fail) throw StateError('busy');
    restored.add(t.id);
    for (final file in before.files.entries) {
      await File(file.value).copy(file.key);
    }
    if (before.exists) {
      values[t.id] = before.content;
    } else {
      values.remove(t.id);
    }
  }
}

class _PreviewJournal extends Journal {
  _PreviewJournal(super.library, super.host, this.record);
  final JournalRecord record;
  @override
  Future<JournalRecord> load(String id, {bool recovery = false}) async {
    expect(recovery, isTrue);
    return record;
  }
}

class _EditDuringMark extends Journal {
  _EditDuringMark(super.library, super.host, this.edit);
  final void Function() edit;

  @override
  Future<void> mark(String id, int step, String state, {Snap? after}) async {
    await super.mark(id, step, state, after: after);
    if (step == 1 && state == 'started') edit();
  }
}

void main() {
  late Library db;
  late Directory dir;
  late Fake host;
  late Journal j;
  Coordinator fresh() => Coordinator(j);
  setUp(() async {
    dir = await Directory.systemTemp.createTemp();
    db = await Library.open(dir);
    host = Fake()..values['first'] = 0;
    j = Journal(db, Host(platform: host));
  });
  tearDown(() {
    db.close();
    dir.deleteSync(recursive: true);
  });
  const all = {'colors', 'ime'};
  final plan = Plan(
    steps: [
      Step(Target('first', 1), {'colors'}),
      Step(Target('second', 1), {'ime'}),
    ],
  );
  testWidgets('还原记录展开异步加载备份', (tester) async {
    final coordinator = fresh();
    final result = await tester.runAsync(() => coordinator.apply(plan));
    expect(result!.status, 'verified');
    final record = await tester.runAsync(
      () => j.load(result.id!, recovery: true),
    );
    final preview = Coordinator(_PreviewJournal(db, j.host, record!));
    await tester.pumpWidget(
      DeskoraApp(
        home: Scaffold(body: HistoryView(coordinator: preview)),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(result.id!));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('还原所选'), findsOneWidget);
    expect(host.restored, isEmpty);
  });
  test('R3 第二步中断', () async {
    final id = await j.begin(plan);
    for (final (i, s) in plan.steps.indexed) {
      await j.mark(id, i, 'started');
      await host.write(s.target);
      await j.mark(id, i, 'applied', after: await host.capture(s.target));
    }
    expect(await fresh().recoverable(), [id]);
    await fresh().revert(id, all);
    expect(host.restored, ['second', 'first']);
  });
  test('R3 未知写后状态', () async {
    final id = await j.begin(plan);
    await j.mark(id, 0, 'started');
    await host.write(plan.steps.first.target);
    expect((await fresh().revert(id, all)).conflicts, contains('first'));
    expect(host.restored, isEmpty);
  });
  test('R3 外部更改保留', () async {
    final id = (await fresh().apply(plan)).id!;
    host.values['first'] = 5;
    expect((await fresh().revert(id, all)).conflicts, contains('first'));
    expect(host.values['first'], 5);
    await fresh().revert(id, all, overwrite: {'first'});
    expect(host.values['first'], 0);
  });
  test('R3 回滚失败重试', () async {
    host.failFinal = true;
    host.fail = true;
    final r = await fresh().apply(plan);
    expect(await fresh().recoverable(), [r.id]);
    host.fail = false;
    await fresh().revert(r.id!, all);
    expect(host.restored, ['second', 'first']);
  });
  test('R3 双击及新记录优先', () async {
    final a = fresh().apply(plan);
    await fresh().apply(plan);
    final id = (await a).id!;
    expect(host.writes, 2);
    final newer = (await fresh().apply(plan)).id!;
    expect((await fresh().revert(id, all)).conflicts, isNotEmpty);
    await fresh().revert(newer, all);
    await fresh().revert(id, all);
    expect(host.values, {'first': 0});
  });
  test('R3 共享目标部分还原', () async {
    final id = (await fresh().apply(
      Plan(steps: [Step(Target('first', 1), all)]),
    )).id!;
    await fresh().revert(id, {'ime'});
    expect(host.values['first'], 1);
    await fresh().revert(id, {'colors'});
    expect(host.values['first'], 0);
  });

  test('预检变化要求重新确认', () async {
    final r = await fresh().apply(
      Plan(
        steps: plan.steps,
        refresh: () => Plan(steps: []),
      ),
    );
    expect(r.status, 'changed');
    expect(host.writes, 0);
  });
  test('复核失败自动回滚', () async {
    host.failFinal = true;
    expect((await fresh().apply(plan)).status, 'rolledBack');
    expect(host.restored, ['second', 'first']);
    expect(await fresh().recoverable(), isEmpty);
  });
  test('共享文件不能单独覆盖', () async {
    final f = File('${dir.path}/common')..writeAsStringSync('test');
    final id = (await fresh().apply(
      Plan(
        steps: [
          for (final s in plan.steps)
            Step(Target(s.target.id, 1, fileRefs: {f.path}), s.modules),
        ],
      ),
    )).id!;
    expect((await fresh().revert(id, {'ime'})).conflicts, contains('second'));
    expect(host.restored, isEmpty);
  });
  test('还原中断可重新核验', () async {
    final id = (await fresh().apply(plan)).id!;
    await j.mark(id, 1, 'restoring');
    expect(await fresh().recoverable(), [id]);
    await fresh().revert(id, all);
    expect(host.restored, ['second', 'first']);
  });

  test('核验失败不能凭预期内容回滚', () async {
    host.bad = 'second';
    final r = await fresh().apply(plan);
    expect(r.conflicts, contains('second'));
    expect(host.restored, ['first']);
  });
  for (final valid in [true, false]) {
    test('写入时外部文件变更保持原样 verify=$valid', () async {
      final file = File('${dir.path}/external')..writeAsStringSync('before');
      host.afterWrite = (_) => file.writeAsStringSync('outside');
      if (!valid) host.bad = 'first';
      final r = await fresh().apply(
        Plan(
          steps: [
            Step(Target('first', 1, fileRefs: {file.path}), all),
          ],
        ),
      );
      expect(file.readAsStringSync(), 'outside');
      expect(r.conflicts, contains('first'));
      expect(host.restored, isEmpty);
    });
  }
  test('备份损坏只阻止依赖步骤，修复后可重试', () async {
    final file = File('${dir.path}/backup')..writeAsStringSync('before');
    final id = (await fresh().apply(
      Plan(
        steps: [
          plan.steps.first,
          Step(Target('second', 1, fileRefs: {file.path}), {'ime'}),
        ],
      ),
    )).id!;
    final backup = File(
      (await j.load(id)).steps.last.before.files.values.single,
    );
    backup.writeAsStringSync('broken');
    final r = await fresh().revert(id, all);
    expect(host.restored, ['first']);
    expect(r.remaining, {'second'});
    backup.writeAsStringSync('before');
    expect((await fresh().revert(id, all)).remaining, isEmpty);
    expect(host.restored, ['first', 'second']);
  });
  test('生产主机拒绝未关联计划', () async {
    final c = Coordinator(Journal(db, Host(platform: host, library: db)));
    expect((await c.apply(plan)).status, 'changed');
    expect(host.writes, 0);
  });
  test('外部文件改动需主动覆盖并核验', () async {
    final file = File('${dir.path}/external')..writeAsStringSync('before');
    final id = (await fresh().apply(
      Plan(
        steps: [
          Step(Target('first', 1, fileRefs: {file.path}), all),
        ],
      ),
    )).id!;
    file.writeAsStringSync('outside');
    final r = await fresh().revert(id, all);
    expect(r.conflicts, contains('first'));
    expect(file.readAsStringSync(), 'outside');
    expect(
      (await fresh().revert(
        id,
        all,
        overwrite: {'first'},
        reviewed: r.details,
      )).status,
      'restored',
    );
    expect(file.readAsStringSync(), 'before');
  });

  for (final external in [false, true]) {
    test('声明写后文件摘要并跨重启还原，外部更改 $external', () async {
      final file = File('${dir.path}/theme')..writeAsStringSync('old');
      final hashes = {file.path: sha256.convert('new'.codeUnits).toString()};
      final t = Target(
        'first',
        1,
        fileRefs: {file.path},
        expectedFileHashes: hashes,
      );
      hashes.clear();
      host.afterWrite = (_) => file.writeAsStringSync('new');
      final result = await fresh().apply(Plan(steps: [Step(t, all)]));
      expect(result.status, 'verified');
      expect(file.readAsStringSync(), 'new');
      if (external) file.writeAsStringSync('external');
      final r = await fresh().revert(result.id!, all);
      expect(r.status, external ? 'partial' : 'restored');
      expect(file.readAsStringSync(), external ? 'external' : 'old');
      expect(host.restored, external ? [] : ['first']);
    });
  }
  test('摘要只能声明备份范围内文件', () {
    expect(
      () => Target(
        'first',
        1,
        expectedFileHashes: {'unknown': sha256.convert([]).toString()},
      ),
      throwsArgumentError,
    );
    expect(
      () => Target(
        'first',
        1,
        fileRefs: {'file'},
        expectedFileHashes: {'file': 'bad'},
      ),
      throwsArgumentError,
    );
  });

  for (final dynamicRef in [true, false]) {
    test('跨目标文件写入在首步前阻止 动态关联 $dynamicRef', () async {
      final file = File('${dir.path}/shared')..writeAsStringSync('old');
      final alias = '${dir.path}/sub/../SHARED';
      if (dynamicRef) host.refs['second'] = {file.path: 'ref'};
      final draft = Plan(
        steps: [
          Step(
            Target(
              'first',
              1,
              fileRefs: {file.path},
              expectedFileHashes: {
                file.path: sha256.convert('new'.codeUnits).toString(),
              },
            ),
            {'colors'},
          ),
          Step(Target('second', 1, fileRefs: dynamicRef ? {} : {alias}), {
            'ime',
          }),
        ],
      );
      if (!dynamicRef) {
        expect(draft.conflicts, containsAll(['first', 'second']));
      }
      host.afterWrite = (_) => file.writeAsStringSync('new');
      final result = await fresh().apply(draft);
      expect(host.writes, 0);
      expect(result.status, 'changed');
      expect(await fresh().recoverable(), isEmpty);
      expect(file.readAsStringSync(), 'old');
    });
  }
  test('开始前外部变化不视为已触及', () async {
    host.afterWrite = (_) => host.values['second'] = 'outside';
    final r = await fresh().apply(plan);
    expect(r.status, 'rolledBack');
    expect(host.restored, ['first']);
    expect(host.values['second'], 'outside');
  });
  test('写入开始标记期间的外部变化保留且仅回滚已写入步骤', () async {
    j = _EditDuringMark(db, j.host, () => host.values['second'] = 'outside');
    final r = await fresh().apply(plan);
    expect(host.writes, 1);
    expect(host.values, {'first': 0, 'second': 'outside'});
    expect(host.restored, ['first']);
    expect(r.status, 'rolledBack');
    expect(r.conflicts, isEmpty);
    expect((await j.load(r.id!)).steps.last.state, 'restored');
    expect(await fresh().recoverable(), isEmpty);
  });
  test('相对路径与绝对路径使用同一文件键', () {
    expect(
      windowsFileKey('./SHARED'),
      windowsFileKey(File('shared').absolute.path),
    );
  });
}
