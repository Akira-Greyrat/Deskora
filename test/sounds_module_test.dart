import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:deskora/main.dart';
import 'package:deskora/apply/coordinator.dart';
import 'package:deskora/apply/module.dart';
import 'package:deskora/apply/planner.dart';
import 'package:deskora/apply/journal.dart';
import 'package:deskora/library/store.dart';
import 'package:deskora/packages/format.dart';
import 'package:deskora/sounds/module.dart';
import 'package:deskora/windows/sounds_host.dart';

class VirtualSettings implements SoundSettings {
  final volume = 38;
  final values = <String, SoundValue>{
    'SystemNotification': (1, ''),
    'SystemHand': (2, '%windir%/media/custom.wav'),
    'SystemExit': (1, 'unchanged'),
  };
  final writes = <String>{};
  @override
  SoundValue? read(String event, {bool standard = false}) =>
      standard ? (2, 'default.wav') : values[event];
  @override
  SoundValue scheme = (1, 'Personal');
  @override
  void replace(String event, SoundValue? value) {
    writes.add(event);
    if (value == null) {
      values.remove(event);
    } else {
      values[event] = value;
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Library lib;
  late String id;
  setUp(() async {
    final dir = await Directory.systemTemp.createTemp('sounds-');
    addTearDown(() => dir.delete(recursive: true));
    lib = await Library.open(Directory(p.join(dir.path, 'library')));
    addTearDown(lib.close);
    id = await lib.ingest(
      await File(p.join(dir.path, 'tone.wav')).writeAsBytes([
        ...'RIFF'.codeUnits,
        38,
        0,
        0,
        0,
        ...'WAVEfmt '.codeUnits,
        16,
        0,
        0,
        0,
        1,
        0,
        1,
        0,
        64,
        31,
        0,
        0,
        128,
        62,
        0,
        0,
        2,
        0,
        16,
        0,
        ...'data'.codeUnits,
        2,
        0,
        0,
        0,
        0,
        0,
      ]),
    );
  });
  for (final changeScheme in [true, false]) {
    test('WAV 校验期间${changeScheme ? "切换方案" : "更改事件"}，零写入', () async {
      final settings = VirtualSettings();
      final adapter = SoundsHost(lib, settings);
      final target = Target('sounds.SystemNotification', id, assets: {id});
      await adapter.capture(target);
      final writing = adapter.write(target);
      if (changeScheme) {
        settings.scheme = (1, 'Other');
      } else {
        settings.values['SystemNotification'] = (1, 'user.wav');
      }
      final current = {...settings.values};
      await expectLater(writing, throwsStateError);
      expect(settings.writes, isEmpty);
      expect(settings.values, current);
    });
  }
  test('R4 三种原值互不混淆', () async {
    final settings = VirtualSettings();
    final before = {...settings.values};
    final host = Host(
      platform: SoundsHost(lib, settings),
      library: lib,
      modules: {'sounds': SoundModule.new},
      capabilities: {SoundModule.capability},
    );
    final c = Coordinator(Journal(lib, host));
    final events = {
      'SystemNotification': id,
      'SystemHand': id,
      'SystemAsterisk': 'default',
      'SystemExclamation': 'silent',
    };
    final plan = prepare(
      Bundle(
        kind: 'scheme',
        name: 'demo',
        modules: {
          'sounds': {'events': events},
        },
        assets: {id},
      ),
      {'sounds'},
      host,
    );
    final result = await c.apply(plan);
    expect(result.status, 'verified');
    expect(settings.values['SystemNotification'], (1, lib.resolve(id).path));
    expect(settings.values['SystemHand'], (1, lib.resolve(id).path));
    expect(settings.values['SystemAsterisk'], (2, 'default.wav'));
    expect(settings.values['SystemExclamation'], (1, ''));
    expect(settings.volume, 38);
    expect((await c.revert(result.id!, {'sounds'})).status, 'restored');
    expect(settings.values, before);
    expect(settings.writes, events.keys.toSet());
  });
  test('拒绝损坏 WAV、未知事件和外部路径', () async {
    for (final data in [
      {'unknown': 'silent'},
      {'SystemHand': 'bad.wav'},
    ]) {
      expect(
        () => SoundModule().parse({'events': data}),
        throwsFormatException,
      );
    }
    await lib.resolve(id).writeAsBytes([1, 2, 3]);
    await expectLater(resolveWave(lib, id), throwsA(anything));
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

    await tap(find.byKey(const ValueKey('桌面背景')));
    await tap(find.text('声音'));
    await tap(find.text('保持原样').first);
    await tap(find.text('无声').last);
    await tap(find.text('保存声音'));
    final row = (await lib.versions('sounds')).single;
    expect(await lib.loadVersion(row['id'] as int), {
      'events': {'SystemNotification': 'silent'},
    });
    await tap(find.text('打开已保存版本'));
    await tap(find.textContaining('·  #'));
    await tap(find.text('预览变更'));
    expect(find.textContaining('系统环境未验证'), findsOneWidget);
  });
}
