import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:deskora/main.dart';
import 'package:path/path.dart' as p;
import 'package:deskora/apply/coordinator.dart';
import 'package:deskora/apply/journal.dart';
import 'package:deskora/apply/module.dart';
import 'package:deskora/apply/planner.dart';
import 'package:deskora/apply/runtime.dart';
import 'package:deskora/icons/module.dart';
import 'package:deskora/library/store.dart';
import 'package:deskora/packages/format.dart';
import 'package:deskora/windows/icons_host.dart';

class FakeShell implements IconSettings {
  final attrs = <String, int>{};
  Map<String, Object?> registry = {'type': 2, 'bytes': 'AQI='};
  int notifications = 0;
  bool changeArgs = false;
  void Function()? onDirectoryCheck;
  void Function()? onSetAttributes;
  @override
  Map<String, Object?> readSystem(String slot) => registry;
  @override
  void writeSystem(String slot, Map<String, Object?> data) => registry = data;
  @override
  int attributes(String path, {required bool directory}) {
    if (directory) onDirectoryCheck?.call();
    return attrs[path] ?? (directory ? 16 : 32);
  }

  @override
  void setAttributes(String path, int flags) {
    onSetAttributes?.call();
    attrs[path] = flags;
  }

  @override
  Map<String, Object?> shortcut(String path, {String? icon}) {
    final file = File(path);
    if (icon != null) file.writeAsStringSync(icon);
    final value = file.readAsStringSync();
    return {
      'target': 'demo.exe',
      'arguments': changeArgs && value != 'original' ? 'changed' : '--safe',
      'workdir': 'work',
      'icon': value,
      'index': 0,
    };
  }

  @override
  void refresh(String? path) {
    notifications++;
  }
}

void main() {
  late Directory root, folder;
  late File link, ini;
  late Library library;
  late FakeShell shell;
  late Bundle bundle;
  late Map<String, String> bindings;
  late Coordinator coordinator;
  late String id;
  Host host(Map<String, String> paths) => Host(
    platform: IconsHost(library, shell),
    modules: {'icons': IconModule.new},
    library: library,
    bindings: paths,
    capabilities: {'icons.writable'},
  );
  Plan plan() => prepare(bundle, {'icons'}, coordinator.host);
  const original =
      '; comment\r\n[.ShellClassInfo]\r\nIconFile=legacy.ico\r\nIconIndex=1\r\nInfoTip=keep\r\n[other]\r\nIconResource=keep\r\n';
  setUp(() async {
    root = await Directory.systemTemp.createTemp('deskora-icons-');
    library = await Library.open(Directory(p.join(root.path, 'library')));
    id = await library.ingest(File('windows/runner/resources/app_icon.ico'));
    shell = FakeShell();
    folder = await Directory(p.join(root.path, 'dir')).create();
    link = await File(p.join(root.path, 'demo.lnk')).writeAsString('original');
    ini = await File(p.join(folder.path, 'desktop.ini'))
        .writeAsString(original);
    bindings = {
      'desktop.icon.folder': folder.path,
      'desktop.icon.shortcut': link.path,
    };
    coordinator = Coordinator(Journal(library, host(bindings)));
    bundle = Bundle(
      kind: 'scheme',
      name: 'icons',
      modules: {
        'icons': {
          'targets': {'system': id, 'folder': id, 'shortcut': id},
        },
      },
      assets: {id},
    );
  });
  tearDown(() async {
    library.close();
    await root.delete(recursive: true);
  });
  test('路径不进入方案，接收端未绑定时仅可应用系统图标', () {
    final module = IconModule();
    final data = module.parse(bundle.modules['icons']!);
    expect(module.export(), data);
    expect(jsonEncode(module.export()), isNot(contains(root.path)));
    expect(
      () => module.parse({...data, 'bindings': bindings}),
      throwsFormatException,
    );
    expect(
      () => module.parse({
        'targets': {link.path: id},
      }),
      throwsFormatException,
    );
    final checked = prepare(bundle, {'icons'}, host({}));
    expect(checked.steps.single.target.id, 'desktop.icon.system');
    expect(checked.manual.map((m) => m.reason), [
      ManualReason.unbound,
      ManualReason.unbound,
    ]);
    expect(
      prepare(bundle, {'icons'}, desktopCoordinator(library).host).canApply,
      isFalse,
    );
  });
  test('R2 快捷方式参数和文件夹配置', () async {
    final before = await Future.wait(
      plan().steps.map((s) => coordinator.adapter.capture(s.target)),
    );
    final result = await coordinator.apply(plan());
    expect(result.status, 'verified');
    final current = shell.shortcut(link.path);
    expect(current['icon'], library.resolve(id).path);
    expect(current['target'], 'demo.exe');
    expect(current['workdir'], 'work');
    expect(current['arguments'], '--safe');
    expect(shell.registry['type'], 1);
    expect(shell.attrs[folder.path], 17);
    final content = ini.readAsBytesSync();
    expect(content.take(2), [255, 254]);
    final text = String.fromCharCodes([
      for (var i = 2; i < content.length; i += 2)
        content[i] | (content[i + 1] << 8),
    ]);
    expect(text, contains('IconResource=${library.resolve(id).path},0\r\n'));
    expect(text, contains('InfoTip=keep\r\n[other]\r\nIconResource=keep\r\n'));
    expect(text, isNot(contains('IconFile=')));
    final reopened = Coordinator(Journal(library, host({})));
    expect((await reopened.revert(result.id!, {'icons'})).status, 'restored');
    for (final (i, s) in plan().steps.indexed) {
      expect(
        (await reopened.adapter.capture(s.target)).toJson(),
        before[i].toJson(),
      );
    }
    expect(ini.readAsStringSync(), original);
    expect(shell.notifications, 6);
  });
  test('写后参数变化会撤销整次操作', () async {
    shell.changeArgs = true;
    await ini.delete();
    expect((await coordinator.apply(plan())).status, 'rolledBack');
    expect(link.readAsStringSync(), 'original');
    expect(ini.existsSync(), isFalse);
    expect(shell.registry['type'], 2);
  });
  test('外部修改保留，按目标报告冲突', () async {
    final result = await coordinator.apply(plan());
    await link.writeAsString('external');
    final restored = await coordinator.revert(result.id!, {'icons'});
    expect(restored.conflicts, {'desktop.icon.shortcut'});
    expect(link.readAsStringSync(), 'external');
    expect(ini.readAsStringSync(), original);
  });
  test('未验收的适配器拒绝读取和写入本机', () async {
    final adapter = AdapterRegistry(
      desktopModules(library, canWriteIcons: () => false),
    );
    for (final step in plan().steps) {
      await expectLater(adapter.capture(step.target), throwsStateError);
      await expectLater(adapter.write(step.target), throwsStateError);
    }
    expect(link.readAsStringSync(), 'original');
    expect(ini.readAsStringSync(), original);
  });
  testWidgets('桌面入口、实际 ICO 预览、草稿保护、版本和预检', (tester) async {
    tester.view.physicalSize = const Size(1440, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(DeskoraApp.desktop(library: library));
    await tester.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await tester.ensureVisible(f);
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.byKey(const ValueKey('其他美化')));
    await tap(find.text('图标'));
    final selectedImage = find.descendant(
      of: find.byKey(const ValueKey('slot-system')),
      matching: find.byType(Image),
    );
    await tester.tap(find.text('app_icon.ico'));
    await tester.pump();
    await tester.tap(find.text('快捷方式'));
    for (var i = 0; i < 100 && selectedImage.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(selectedImage, findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('slot-shortcut')),
        matching: find.byType(Image),
      ),
      findsNothing,
    );
    await tap(find.text('快捷方式'));
    await tester.enterText(
      find.widgetWithText(TextField, '本机 .lnk 文件路径'),
      link.path,
    );
    await tap(find.text('app_icon.ico'));
    await tap(find.text('壁纸'));
    expect(find.text('保存当前更改？'), findsOneWidget);
    await tap(find.text('取消'));
    await tap(find.text('保存图标'));
    final version = (await library.versions('icons')).single;
    expect(await library.loadVersion(version['id'] as int), {
      'targets': {'system': id, 'shortcut': id},
    });
    await tap(find.text('打开已保存版本'));
    await tap(find.textContaining('·  #'));
    await tap(find.text('快捷方式'));
    expect(find.text(link.path), findsNothing);
    await tap(find.text('预览变更'));
    expect(find.textContaining('系统环境未验证'), findsOneWidget);
  });
  test('无法可靠备份的配置在首次写入之前停止', () async {
    await ini.writeAsBytes([0xff, 0x01]);
    final result = await coordinator.apply(plan());
    expect(result.status, 'failed');
    expect(shell.notifications, 0);
    expect(shell.registry['type'], 2);
    expect(link.readAsStringSync(), 'original');
    expect(ini.readAsBytesSync(), [0xff, 0x01]);
  });
  Target folderTarget() =>
      plan().steps.singleWhere((s) => s.target.field == '普通文件夹').target;
  test('快照后新建的 desktop.ini 不得覆盖', () async {
    await ini.delete();
    final target = folderTarget();
    expect((await coordinator.adapter.capture(target)).exists, isFalse);
    await ini.writeAsString('external');
    await expectLater(
      coordinator.adapter.write(target),
      throwsA(isA<FileSystemException>()),
    );
    expect(ini.readAsStringSync(), 'external');
    expect(shell.attrs, isEmpty);
    expect(shell.notifications, 0);
  });
  test('独占创建 desktop.ini 失败时不能在回滚中删除外部文件', () async {
    await ini.delete();
    final target = folderTarget();
    var reads = 0;
    shell.onDirectoryCheck = () {
      if (++reads == 2) ini.writeAsStringSync('external');
    };
    await expectLater(
      coordinator.adapter.write(target),
      throwsA(isA<FileSystemException>()),
    );
    expect(ini.readAsStringSync(), 'external');
    expect(shell.attrs, isEmpty);
    expect(shell.notifications, 0);
  });
  test('本次新建 desktop.ini 后设置属性失败仍会回滚', () async {
    await ini.delete();
    shell.onSetAttributes = () {
      shell.onSetAttributes = null;
      throw StateError('模拟属性写入失败');
    };
    await expectLater(
      coordinator.adapter.write(folderTarget()),
      throwsStateError,
    );
    expect(ini.existsSync(), isFalse);
    expect(shell.attrs[folder.path], 16);
  });
}
