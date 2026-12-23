import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:deskora/apply/module.dart';
import 'package:deskora/apply/planner.dart';
import 'package:deskora/apply/runtime.dart';
import 'package:deskora/ime/draft.dart';
import 'package:deskora/ime/ime_module.dart';
import 'package:deskora/library/store.dart';
import 'package:deskora/windows/capabilities.dart';
import 'package:deskora/windows/text_input_host.dart';

class _CountingAdapter implements PlatformAdapter {
  final writes = <Target>[];
  @override
  Future<void> write(Target target) async => writes.add(target);
  @override
  Future<void> restore(Target target, Snap before) async => writes.add(target);
  @override
  Future<Snap> capture(Target target) async => throw StateError('不应采集');
  @override
  Future<bool> verify(Target target) async => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late Library lib;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp();
    lib = await Library.open(dir);
  });
  tearDown(() async {
    lib.close();
    await dir.delete(recursive: true);
  });
  test('逐项区分未知、缺少微软拼音和旧版兼容，均不写入', () async {
    final adapter = _CountingAdapter();
    Host fixture({int? build, Set<String> facts = const {}}) => Host(
      platform: adapter,
      modules: {'ime': ImeModule.new},
      build: build,
      capabilities: facts,
    );
    final unknown = fixture();
    final legacy = fixture(
      build: 12345,
      facts: {'ime.pinyin.installed', 'ime.pinyin.legacy'},
    );
    final missing = fixture(facts: {'ime.pinyin.missing'});
    expect(imeSupport(unknown)['image'], Support.assisted);
    expect(imeSupport(unknown)['shade'], Support.preview);
    expect(imeSupport(legacy)['image'], Support.preview);
    expect(imeSupport(missing)['image'], Support.preview);
    final draft = ImeDraft.fromMap({'font': 17.5});
    for (final entry in {
      unknown: ['Windows 构建　未知', '微软拼音　未知', '旧版兼容　未知'],
      legacy: ['12345 · 未验证', '微软拼音　已安装', '旧版兼容　已启用'],
      missing: ['微软拼音　未安装', '旧版兼容　不适用'],
    }.entries) {
      final plan = prepare(draft.bundle('测试'), {'ime'}, entry.key);
      expect(plan.steps, isEmpty);
      expect(plan.modules['ime']!.export(), draft.toMap());
      final guide = await recordImeGuide(
        lib,
        draft,
        entry.key,
        read: (_, _) => null,
      );
      for (final reason in [...entry.value, '完整备份　不可用']) {
        expect(guide.text, contains(reason));
      }
      expect(adapter.writes, isEmpty);
    }
  });
  test('保留独立图片和可读原值，后续操作不覆盖', () async {
    final draft = await ImeDraft.template(templates.keys.first)
        .materialize(lib);
    final host = desktopCoordinator(lib).host;
    final first = await recordImeGuide(
      lib,
      draft,
      host,
      read: (_, name) => name == 'SelectedThemeName' ? '原主题' : null,
    );
    final next = await recordImeGuide(
      lib,
      draft,
      host,
      read: (_, _) => throw const OSError(),
    );
    expect(next.file.path, isNot(first.file.path));
    expect(await first.file.readAsString(), contains('原主题'));
    expect(await next.file.readAsString(), contains('无法读取'));
    expect(
      await first.picture!.readAsBytes(),
      await lib.resolve(draft.image!).readAsBytes(),
    );
  });
}
