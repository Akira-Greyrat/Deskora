import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:deskora/main.dart';
import 'package:deskora/apply/coordinator.dart';
import 'package:deskora/apply/journal.dart';
import 'package:deskora/apply/planner.dart';
import 'package:deskora/library/store.dart';
import 'package:deskora/packages/format.dart';
import 'package:deskora/windows/colors_host.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:deskora/apply/module.dart';
import 'package:deskora/colors/module.dart';

class Fake implements ColorSettings {
  Fake(this.theme);
  @override
  final File theme;
  final values = <String, int>{
    'systemDark': 0,
    'appsDark': 1,
    'accent': 0xffaabbcc,
  };
  final writes = <String>{};
  bool rewrite = false;
  @override
  int? read(String key) => values[key];
  @override
  void replace(String key, int? value) {
    writes.add(key);
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  @override
  Future<void> notify() async {
    if (rewrite) await theme.writeAsString('external');
  }
}

class RollbackFailure extends Fake {
  RollbackFailure(super.theme);
  int notifications = 0;
  final cause = StateError('初次通知失败');
  @override
  Future<void> notify() async {
    notifications++;
    if (notifications == 1) throw cause;
    throw StateError('回滚通知失败');
  }

  @override
  int? read(String key) {
    if (notifications == 1 && key == 'transparency') throw StateError('读取失败');
    return super.read(key);
  }

  @override
  void replace(String key, int? value) {
    if (notifications == 1 && key == 'accent') throw StateError('恢复失败');
    super.replace(key, value);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Library lib;
  late Fake fake;
  late Coordinator coordinator;
  Host host([String? restriction]) => Host(
    platform: ColorsHost(fake),
    modules: {'colors': ColorModule.new},
    capabilities: {'colors.writable', ?restriction},
  );
  setUp(() async {
    final temp = await Directory.systemTemp.createTemp('colors-');
    addTearDown(() => temp.delete(recursive: true));
    lib = await Library.open(Directory(p.join(temp.path, 'library')));
    addTearDown(lib.close);
    fake = Fake(
      await File(p.join(temp.path, 'Custom.theme')).writeAsString('original'),
    );
    coordinator = Coordinator(Journal(lib, host()));
  });
  Plan plan(Map<String, Object?> fields, [String? restriction]) => prepare(
    Bundle(
      kind: 'scheme',
      name: 'demo',
      modules: {'colors': fields},
      assets: {},
    ),
    {'colors'},
    host(restriction),
  );
  for (final item in const <String, Object>{
    'transparency': false,
    'systemDark': false,
    'accent': '#AA3311',
  }.entries) {
    test('单项写入和还原 ${item.key}', () async {
      final original = {...fake.values};
      final result = await coordinator.apply(plan({item.key: item.value}));
      expect(result.status, 'verified');
      expect(
        (await coordinator.revert(result.id!, {'colors'})).status,
        'restored',
      );
      expect(fake.writes, {item.key});
      expect(fake.values, original);
    });
  }
  test('组合写入失败后逐项回滚、通知并保留原始异常', () async {
    final settings = RollbackFailure(fake.theme);
    final target = plan({
      'appsDark': true,
      'systemDark': false,
      'accent': '#123456',
      'transparency': true,
    }).steps.single.target;
    await expectLater(
      ColorsHost(settings).write(target),
      throwsA(
        isA<ColorRollbackException>()
            .having((e) => e.cause, 'cause', same(settings.cause))
            .having(
              (e) => e.failures.keys,
              'failures',
              unorderedEquals(['transparency', 'accent', 'notify']),
            ),
      ),
    );
    expect(settings.notifications, 2);
    expect(settings.values, {
      'systemDark': 0,
      'appsDark': 1,
      'accent': 0xff563412,
      'transparency': 1,
    });
  });
  test('R3 对比度和独立模式', () async {
    const app = {'appsDark': true};
    for (final flag in ['colors.contrast', 'colors.policy']) {
      expect(plan(app, flag).steps, isEmpty);
    }
    final result = await coordinator.apply(plan(app));
    expect(result.status, 'verified');
    expect(fake.writes, {'appsDark'});
    expect(fake.values['appsDark'], 0);
    expect(
      (await coordinator.revert(result.id!, {'colors'})).status,
      'restored',
    );
    expect(fake.values['appsDark'], 1);
    expect(fake.writes, {'appsDark'});
  });
  test('组合还原保留混合模式与缺失值', () async {
    final original = {...fake.values};
    final result = await coordinator.apply(
      plan({
        'appsDark': true,
        'systemDark': false,
        'accent': '#123456',
        'transparency': true,
      }),
    );
    expect(result.status, 'verified');
    expect(fake.values, {
      'appsDark': 0,
      'systemDark': 1,
      'accent': 0xff563412,
      'transparency': 1,
    });
    expect(
      (await coordinator.revert(result.id!, {'colors'})).status,
      'restored',
    );
    expect(fake.values, original);
  });
  test('异步改写主题文件不允许通过核验或覆盖', () async {
    fake.rewrite = true;
    final result = await coordinator.apply(plan({'systemDark': false}));
    expect(result.status, 'partial');
    expect(await fake.theme.readAsString(), 'external');
    expect(
      (await coordinator.journal.load(result.id!)).steps.single.before.files,
      isNotEmpty,
    );
  });
  test('非法导入无计划', () {
    for (final data in [
      {'accent': 'abc'},
      {'appsDark': 1},
      {'foo': true},
      <String, Object?>{},
    ]) {
      expect(plan(data).manual.single.reason, ManualReason.invalidConfig);
    }
  });
  testWidgets('入口、勾选、版本和预检', (tester) async {
    tester.view.physicalSize = const Size(1440, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(DeskoraApp.desktop(library: lib));
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.byKey(const ValueKey('其他美化')));
    await tap(find.text('配色'));
    await tap(find.byKey(const ValueKey('include.systemDark')));
    await tap(find.text('保存配色'));
    final row = (await lib.versions('colors')).single;
    expect(
      await lib.loadVersion(row['id'] as int),
      isNot(contains('systemDark')),
    );
    await tap(find.text('打开已保存版本'));
    await tap(find.textContaining('·  #'));
    await tap(find.text('预览变更'));
    expect(find.textContaining('系统环境未验证'), findsOneWidget);
  });
}
