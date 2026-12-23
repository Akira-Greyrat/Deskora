import 'dart:convert';

import 'package:deskora/shell/dialog.dart';

import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:deskora/apply/module.dart';
import 'package:deskora/apply/runtime.dart';
import 'package:deskora/library/store.dart';
import 'package:deskora/main.dart';
import 'package:deskora/packages/format.dart';
import 'package:deskora/schemes/bindings.dart';
import 'package:deskora/schemes/composer.dart';
import 'package:deskora/schemes/preview.dart';

import 'cursor_preview_test.dart' show cur;
import 'package_test.dart' show png;

class NoWrites extends Fake implements PlatformAdapter {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Library sender, receiver;
  late Directory root;
  late File file;
  late Host host;
  late String image;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('deskora-share-');
    addTearDown(() => root.delete(recursive: true));
    sender = await Library.open(Directory(p.join(root.path, 'sender')));
    receiver = await Library.open(Directory(p.join(root.path, 'recipient')));
    addTearDown(sender.close);
    addTearDown(receiver.close);
    host = Host(
      platform: NoWrites(),
      library: receiver,
      modules: desktopCoordinator(receiver).host.modules,
      capabilities: {'icons.writable', 'wallpaper.static', 'monitor:local'},
    );
    file = File(p.join(root.path, 'share.zyscheme'));
    image = await sender.ingest(
      await File(p.join(root.path, 'private.png')).writeAsBytes(png),
    );
  });
  test('R5 六模块独立接收，跨模块去重，未绑定及未选择的目标不写入', () async {
    final cursor = await sender.ingest(
      await File(p.join(root.path, 'private.cur'))
          .writeAsBytes(cur([(size: 8, x: 1, y: 1)])),
    );
    final icon = await sender.ingest(
      File('windows/runner/resources/app_icon.ico'),
    );
    final modules = {
      'cursor': {
        'roles': {'Arrow': cursor},
      },
      'icons': {
        'targets': {'folder': icon, 'shortcut': icon},
      },
      'wallpaper': {
        'images': {'screen1': image},
        'fit': 'fill',
      },
      'ime': {'image': image},
      'colors': {'appsDark': true},
      'sounds': {
        'events': {'DeviceConnect': 'silent'},
      },
    };
    final bundle = compose('远行', [
      for (final entry in modules.entries)
        host.modules[entry.key]!()..parse(entry.value),
    ]);
    expect(bundle.assets, hasLength(3));
    await saveScheme(sender, bundle);
    await writeBundle(bundle, file, sender);
    final archive = ZipDecoder().decodeBytes(await file.readAsBytes());
    expect(archive, hasLength(4));
    final manifest = utf8.decode(archive.findFile('manifest.json')!.content);
    for (final text in ['private', 'sender', 'bindings', 'AppData', 'HKEY_']) {
      expect(manifest, isNot(contains(text)));
      expect(archive.files.any((f) => f.name.contains(text)), isFalse);
    }
    final clean = await importScheme(file, receiver);
    expect(clean.modules, equals(bundle.modules));
    expect(bindAndPrepare(clean, {'icons', 'wallpaper'}, host).steps, isEmpty);
    final picked = bindAndPrepare(clean, {'cursor'}, host).steps;
    expect(picked.single.modules, {'cursor'});
    final version = (await receiver.versions('scheme')).single['id'] as int;
    final paths = {'desktop.icon.folder': root.path, 'screen1': 'local'};
    await LocalBindings(receiver).save(version, paths);
    final reopened = await openScheme(receiver, version);
    expect(await LocalBindings(receiver).read(version), paths);
    expect(
      jsonEncode(await receiver.loadVersion(version)),
      isNot(contains('local')),
    );
    final local = receivingHost(host, paths);
    expect(
      bindAndPrepare(reopened, {'icons', 'wallpaper'}, local).steps,
      hasLength(2),
    );
    expect(sender.journalHistory(), isEmpty);
    expect(receiver.journalHistory(), isEmpty);
    expect(await receiver.remove(image), isFalse);
    expect(
      () => compose(r'C:\Users\sender', [
        host.modules['colors']!()..parse({'appsDark': true}),
      ]),
      throwsFormatException,
    );
  });
  testWidgets('跨库预览不显示发送者标识，再分享逐项列出原包所需能力', (tester) async {
    tester.view.physicalSize = const Size(1440, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const assetOwner = 'SenderAsset715';
    const bindingOwner = 'SenderFolder682';
    await tester.runAsync(() async {
      final source = await File('windows/runner/resources/app_icon.ico')
          .copy(p.join(root.path, '$assetOwner.ico'));
      final icon = await sender.ingest(source);
      final bundle = compose(
        '远行',
        [
          readModule('icons', {
            'targets': {'folder': icon},
          }),
          readModule('ime', {'highlight': '#2B558A'}),
        ],
        requires: const {
          'icons': ['icons.extra'],
          'ime': ['ime.extra'],
        },
      );
      final version = await saveScheme(sender, bundle);
      final folder = await Directory(p.join(root.path, bindingOwner)).create();
      await LocalBindings(sender)
          .save(version, {'desktop.icon.folder': folder.path});
      await writeBundle(await openScheme(sender, version), file, sender);
      await importScheme(file, receiver);
    });
    final version = (await receiver.versions('scheme')).single['id'] as int;
    expect(await LocalBindings(receiver).read(version), isEmpty);
    final senderIds = RegExp('$assetOwner|$bindingOwner');
    expect(
      jsonEncode(await receiver.loadVersion(version)),
      isNot(matches(senderIds)),
    );
    expect(jsonEncode(await receiver.search()), isNot(matches(senderIds)));

    await tester.pumpWidget(DeskoraApp.desktop(library: receiver));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('我的方案')));
    await tester.pumpAndSettle();
    final preview = find.byType(SchemePreview);
    expect(tester.widget<SchemePreview>(preview).modules, isEmpty);
    expect(find.text('方案内容   0 / 6'), findsOneWidget);
    expect(
      find.descendant(of: preview, matching: find.byType(Image)),
      findsNothing,
    );
    expect(await receiver.importedIcons(), isEmpty);
    await tester.tap(find.bySemanticsLabel('打开方案版本'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('远行').last);
    await tester.pumpAndSettle();
    expect(
      tester.widget<SchemePreview>(preview).modules.keys,
      containsAll(['icons', 'ime']),
    );
    expect(
      find.descendant(of: preview, matching: find.byType(Image)),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel(RegExp('模拟预览')), findsWidgets);
    expect(find.textContaining(senderIds, findRichText: true), findsNothing);
    expect(find.bySemanticsLabel(senderIds), findsNothing);

    final export = find.text('导出方案包');
    await tester.ensureVisible(export);
    await tester.tap(export);
    // The dialog waits for real file sizes while the busy indicator animates.
    for (
      var i = 0;
      i < 100 && find.byType(DeskDialog).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byType(DeskDialog), findsOneWidget);
    expect(
      find.textContaining(
        RegExp(r'图标 v1.*icons\.writable、icons\.extra', dotAll: true),
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining(RegExp(r'输入法皮肤 v1.*ime\.extra', dotAll: true)),
      findsOneWidget,
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(receiver.journalHistory(), isEmpty);
  });
  test('已知模块语义损坏，在发布任何资源前拒绝', () async {
    await writeBundle(
      Bundle(
        kind: 'scheme',
        name: '无效',
        modules: {
          'ime': {'image': image},
          'sounds': {
            'events': {'NotKnown': 'silent'},
          },
        },
        assets: {image},
      ),
      file,
      sender,
    );
    await expectLater(importScheme(file, receiver), throwsFormatException);
    expect(await receiver.search(), isEmpty);
    expect(await receiver.versions('scheme'), isEmpty);
  });
  testWidgets('我的方案选择已存模块，保存版本及预检', (tester) async {
    tester.view.physicalSize = const Size(1440, 960);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await receiver.save('colors', '春日', {'appsDark': true}, {});
    await tester.pumpWidget(DeskoraApp.desktop(library: receiver));
    await tester.pumpAndSettle();
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tap(find.byKey(const ValueKey('我的方案')));
    // The busy indicator stays animated while the version dialog is open.
    final choose = find.byKey(const ValueKey('choose.colors'));
    await tester.ensureVisible(choose);
    await tester.tap(choose);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tap(find.textContaining('春日').last);
    await tap(find.text('保存版本'));
    expect(await receiver.versions('scheme'), hasLength(1));
    await tap(find.text('预览变更'));
    expect(find.textContaining('系统环境未验证'), findsOneWidget);
    expect(find.textContaining('appsDark'), findsNothing);
    expect(receiver.journalHistory(), isEmpty);
  });
}
