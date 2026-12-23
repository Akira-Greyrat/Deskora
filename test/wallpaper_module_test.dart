import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:deskora/main.dart';
import 'package:deskora/apply/coordinator.dart';
import 'package:deskora/apply/journal.dart';
import 'package:deskora/apply/planner.dart';
import 'package:deskora/library/store.dart';
import 'package:deskora/packages/format.dart';
import 'package:deskora/windows/wallpaper_host.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:deskora/apply/module.dart';
import 'package:deskora/wallpaper/module.dart';

class Stub implements PlatformAdapter {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('R1 拔屏及重排', () {
    Host host(List<String> ids) => Host(
      platform: Stub(),
      bindings: {'screen2': 'B'},
      capabilities: {for (final id in ids) 'monitor:$id'},
    );
    expect(targetFor('screen2', host(['B', 'A'])), 'B');
    expect(targetFor('screen2', host(['A'])), isNull);
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late Library lib;
  late Fake settings;
  late Coordinator coordinator;
  late Map<String, String> images;
  late Map<String, String> original;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('wallpaper-test-');
    addTearDown(() => temp.delete(recursive: true));
    lib = await Library.open(Directory(p.join(temp.path, 'library')));
    addTearDown(lib.close);
    original = {};
    images = {};
    for (final (index, bytes) in [
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==',
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNg+M/wHwAEAQH/cetH5QAAAABJRU5ErkJggg==',
    ].indexed) {
      final file = await File(p.join(temp.path, '$index.png'))
          .writeAsBytes(base64Decode(bytes));
      original[index == 0 ? 'A' : 'B'] = file.path;
      images['screen${index + 1}'] = await lib.ingest(file);
    }
    settings = Fake({...original});
    coordinator = Coordinator(
      Journal(
        lib,
        Host(
          platform: WallpaperHost(lib, settings),
          library: lib,
          modules: {'wallpaper': WallpaperModule.new},
          bindings: {'screen1': 'A', 'screen2': 'B'},
          capabilities: {'monitor:A', 'monitor:B', 'wallpaper.static'},
        ),
      ),
    );
  });
  Plan plan() => prepare(
    Bundle(
      kind: 'scheme',
      name: 'test',
      modules: {
        'wallpaper': {'images': images, 'fit': 'fit'},
      },
      assets: images.values.toSet(),
    ),
    {'wallpaper'},
    coordinator.host,
  );
  test('双屏静态图及共享布局应用、复读和恢复', () async {
    final result = await coordinator.apply(plan());
    expect(result.status, 'verified');
    expect(settings.paths, {
      'A': lib.resolve(images['screen1']!).path,
      'B': lib.resolve(images['screen2']!).path,
    });
    expect(settings.fit, 'fit');
    expect(
      (await coordinator.revert(result.id!, {'wallpaper'})).status,
      'restored',
    );
    expect(settings.paths, original);
    expect(settings.fit, 'center');
  });
  test('第二屏中断，第一屏撤回', () async {
    settings.fail = true;
    expect((await coordinator.apply(plan())).status, 'rolledBack');
    expect(settings.paths, original);
    expect(settings.fit, 'center');
  });
  test('确认后拔屏停止写入', () async {
    final prepared = plan();
    settings.paths.remove('B');
    expect((await coordinator.apply(prepared)).status, isNot('verified'));
    expect(settings.paths, {'A': original['A']});
    expect(settings.fit, 'center');
  });
  test('聚焦和幻灯片只允许预览，跨机无绑定不猜测', () {
    for (final mode in ['spotlight', 'slideshow', 'unrecoverable']) {
      final host = Host(
        platform: Stub(),
        capabilities: {'monitor:A', 'wallpaper.static', 'wallpaper.$mode'},
      );
      expect(WallpaperModule().detect(host), Support.preview);
      expect(targetFor('screen1', host), isNull);
    }
    expect(plan().modules['wallpaper']!.export()['images'], images);
    expect(
      () => WallpaperModule().parse({
        'images': {'A': images.values.first},
        'fit': 'fill',
      }),
      throwsFormatException,
    );
  });
  testWidgets('入口、选图、版本和预检', (tester) async {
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

    await tap(find.byKey(const ValueKey('桌面背景')));
    await tester.enterText(find.byType(TextField).last, '编辑中的名称');
    await tap(find.byKey(const ValueKey('输入法皮肤')));
    expect(find.text('保存当前更改？'), findsOneWidget);
    await tap(find.text('取消'));
    await tap(find.text('0.png'));
    await tap(find.byKey(const ValueKey('鼠标指针')));
    expect(find.text('导入图片'), findsOneWidget);
    await tap(find.text('取消'));
    await tap(find.text('保存壁纸'));
    expect((await lib.versions('wallpaper')).length, 1);
    await tap(find.text('打开已保存版本'));
    await tap(find.textContaining('·  #'));
    await tap(find.text('预览变更'));
    expect(find.textContaining('系统环境未验证'), findsOneWidget);
  });
}

class Fake implements WallpaperSettings {
  Fake(this.paths);
  Map<String, String> paths;
  String fit = 'center';
  bool fail = false;
  @override
  WallpaperState read() => (paths: {...paths}, fit: fit);
  @override
  void image(String identity, String path) {
    paths[identity] = path;
    if (fail && identity == 'B') {
      fail = false;
      throw StateError('模拟中断');
    }
  }

  @override
  void position(String value) => fit = value;
}
