import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:deskora/apply/coordinator.dart';
import 'package:deskora/apply/journal.dart';
import 'package:deskora/apply/module.dart';
import 'package:deskora/colors/module.dart';
import 'package:deskora/ime/draft.dart';
import 'package:deskora/ime/ime_module.dart';
import 'package:deskora/ime/preview.dart';
import 'package:deskora/library/store.dart';
import 'package:deskora/main.dart' show DeskoraApp;
import 'package:deskora/packages/format.dart';
import 'package:deskora/schemes/bindings.dart';
import 'package:deskora/schemes/composer.dart';
import 'package:deskora/sounds/module.dart';
import 'package:deskora/wallpaper/module.dart';

class _Desktop implements PlatformAdapter {
  static const original = <String, Object?>{
    'colors.personalize': {'appsDark': false},
    'desktop.wallpaper': 'original',
    'sounds.DeviceConnect': 'default',
  };
  final values = {...original};
  final changes = <String>[];

  @override
  Future<Snap> capture(Target target) async =>
      Snap(exists: values.containsKey(target.id), content: values[target.id]);

  @override
  Future<void> write(Target target) async {
    changes.add(target.id);
    values[target.id] = target.desired;
  }

  @override
  Future<bool> verify(Target target) async =>
      sameData(values[target.id], target.desired);

  @override
  Future<void> restore(Target target, Snap before) async {
    changes.add('restore ${target.id}');
    values[target.id] = before.content;
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('离线制作、保存、跨库导入、部分应用及逆序还原', (tester) async {
    final temp = await Directory.systemTemp.createTemp('deskora-offline-');
    addTearDown(() => temp.delete(recursive: true));
    final senderDir = Directory(p.join(temp.path, 'sender'));
    final sender = await Library.open(senderDir);
    late int version;
    late ImeDraft draft;
    try {
      final imported = await ImeDraft.template('晴屿听潮').materialize(sender);
      expect(imported.builtin, isFalse);
      draft = ImeDraft.fromMap({
        ...imported.toMap(),
        'color': '#345678',
        'size': 2,
        'font': 21,
      });
      version = await draft.save(sender, '潮汐');
    } finally {
      sender.close();
    }

    final share = File(p.join(temp.path, '潮汐.zyscheme'));
    final reopened = await Library.open(senderDir);
    try {
      final skin = await reopened.loadVersion(version);
      expect(skin, draft.toMap());
      final scheme = compose('潮汐', [
        readModule('ime', skin),
        readModule('wallpaper', {
          'images': {'screen1': draft.image},
          'fit': 'fill',
        }),
        readModule('colors', {'appsDark': true}),
        readModule('sounds', {
          'events': {'DeviceConnect': 'silent'},
        }),
      ]);
      final saved = await saveScheme(reopened, scheme);
      await LocalBindings(reopened).save(saved, {'screen1': 'sender-screen'});
      await writeBundle(await openScheme(reopened, saved), share, reopened);
      expect(reopened.journalHistory(), isEmpty);
    } finally {
      reopened.close();
    }

    await senderDir.delete(recursive: true);
    final receiver = await Library.open(
      Directory(p.join(temp.path, 'receiver')),
    );
    addTearDown(receiver.close);
    late int received;
    await importScheme(share, receiver, onSaved: (id) => received = id);
    await share.delete();
    final bundle = await openScheme(receiver, received);
    expect(bundle.modules['ime'], draft.toMap());
    expect(bundle.assets, draft.refs);
    expect(await LocalBindings(receiver).read(received), isEmpty);
    final image = receiver.resolve(draft.image!);
    await tester.pumpWidget(
      DeskoraApp(
        home: Scaffold(
          body: ImePreview(
            draft: ImeDraft.fromMap(bundle.modules['ime']!),
            background: FileImage(image),
            name: bundle.name,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('模拟预览'), findsNothing);
    expect(tester.widget<ImePreview>(find.byType(ImePreview)).name, '潮汐');

    final desktop = _Desktop();
    final host = Host(
      library: receiver,
      platform: desktop,
      modules: {
        'ime': ImeModule.new,
        'wallpaper': WallpaperModule.new,
        'colors': ColorModule.new,
        'sounds': SoundModule.new,
      },
      capabilities: {
        'wallpaper.static',
        'monitor:receiver-screen',
        ColorModule.capability,
        SoundModule.capability,
      },
    );
    final unbound = bindAndPrepare(bundle, {'wallpaper'}, host);
    expect(unbound.canApply, isFalse);
    expect(unbound.manual.map((m) => m.reason), contains(ManualReason.unbound));

    final local = receivingHost(host, {'screen1': 'receiver-screen'});
    const selected = {'colors', 'wallpaper'};
    final plan = bindAndPrepare(bundle, selected, local);
    expect(
      plan.manual.map((m) => m.moduleId),
      unorderedEquals(['ime', 'sounds']),
    );
    expect(receiver.journalHistory(), isEmpty);
    expect(desktop.changes, isEmpty);
    final coordinator = Coordinator(Journal(receiver, local));
    final applied = await coordinator.apply(plan);
    expect(applied.status, 'verified');
    expect(desktop.values, {
      ..._Desktop.original,
      'colors.personalize': {'appsDark': true},
      'desktop.wallpaper': {
        'images': {'receiver-screen': draft.image},
        'fit': 'fill',
        'monitors': ['receiver-screen'],
      },
    });
    final restored = await coordinator.revert(applied.id!, selected);
    expect(restored.status, 'restored');
    expect(desktop.values, _Desktop.original);
    expect(desktop.changes, [
      'colors.personalize',
      'desktop.wallpaper',
      'restore desktop.wallpaper',
      'restore colors.personalize',
    ]);
  });
}
