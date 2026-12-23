import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:deskora/apply/module.dart';
import 'package:deskora/apply/planner.dart';
import 'package:deskora/packages/format.dart';
import 'package:deskora/windows/capabilities.dart';

class _Probe implements PlatformAdapter {
  final writes = <Target>[];

  @override
  Future<Snap> capture(Target target) async => throw StateError('read');

  @override
  Future<void> write(Target target) async => writes.add(target);

  @override
  Future<bool> verify(Target target) async => throw StateError('verify');

  @override
  Future<void> restore(Target target, Snap before) async =>
      throw StateError('restore');
}

class _Module implements Module {
  _Module(this.id);

  @override
  final String id;
  Map<String, Object?> _config = const {};

  @override
  Support detect(Host host) => Support.exact;

  @override
  Map<String, Object?> parse(Map<String, Object?> data) => _config = data;

  @override
  List<Target> targets(Host host, Map<String, Object?> data) => [
    Target('shared', data['shared']),
  ];

  @override
  Map<String, Object?> export() => _config;
}

void main() {
  test('R1 写入前冲突', () {
    final platform = _Probe();
    final fake = Host(
      platform: platform,
      modules: {
        'colors': () => _Module('colors'),
        'cursor': () => _Module('cursor'),
      },
    );
    const all = {'cursor', 'colors'};
    Bundle bundle(Object? color, Object? cursor) => Bundle(
      kind: 'scheme',
      name: '测试',
      modules: {
        'cursor': {'shared': cursor},
        'colors': {'shared': color},
      },
      assets: {},
    );

    final clash = bundle('first', 'second');
    final same = bundle(
      {
        'a': 1,
        'b': [2],
      },
      {
        'b': [2],
        'a': 1,
      },
    );
    expect(prepare(clash, all, fake).conflicts.single, 'shared');
    final combined = prepare(same, all, fake);
    expect(combined.steps.length, 1);
    expect(combined.steps.single.modules.toList(), ['colors', 'cursor']);
    expect(combined.stepsForRestore({'colors'}), isEmpty);
    expect(
      combined.stepsForRestore({'colors'}, activeModules: {'colors'}),
      combined.steps,
    );
    expect(platform.writes, isEmpty);
  });

  test('目标与快照可从日志恢复', () {
    final target = Target(
      'theme',
      {
        'attributes': 32,
        'bytes': [0, 255],
      },
      assets: {'asset'},
      fileRefs: {'theme-file'},
    );
    final step = Step(target, {'colors', 'cursor'});
    final restoredStep = Step.fromJson(
      jsonDecode(jsonEncode(step.toJson())) as Map<String, Object?>,
    );
    expect(restoredStep.target.id, 'theme');
    expect(restoredStep.target.desired, target.desired);
    expect(restoredStep.target.assets, {'asset'});
    expect(restoredStep.target.fileRefs, {'theme-file'});
    expect(restoredStep.modules, {'colors', 'cursor'});

    final before = Snap(
      exists: false,
      type: 'binary',
      content: [1, 2, 3],
      files: {'theme-file': 'backup-file'},
    );
    final recovered = Snap.fromJson(
      jsonDecode(jsonEncode(before.toJson())) as Map<String, Object?>,
    );
    expect(recovered.toJson(), before.toJson());
  });

  test('Windows 仅允许已验证配置且具有权限的模块', () {
    final platform = _Probe();
    final bundle = Bundle(
      kind: 'scheme',
      name: '测试',
      modules: {
        'colors': {'shared': true},
      },
      assets: {},
    );
    final factories = {'colors': () => _Module('colors')};
    const verified = [
      WindowsCapabilityProfile(
        build: 26100,
        profile: 'test-profile',
        modules: {'colors'},
      ),
    ];

    Plan plan({
      int build = 26100,
      bool writable = true,
      bool useEvidence = true,
    }) => prepare(
      bundle,
      {'colors'},
      windowsHost(
        platform: platform,
        build: build,
        profile: 'test-profile',
        modules: factories,
        canWrite: writable,
        verified: useEvidence ? verified : verifiedWindowsProfiles,
      ),
    );

    expect(
      plan(useEvidence: false).manual.single.reason,
      ManualReason.unverified,
    );
    expect(plan(build: 1).manual.single.reason, ManualReason.buildMismatch);
    expect(
      plan(writable: false).manual.single.reason,
      ManualReason.permissionDenied,
    );
    expect(plan().canApply, isTrue);
    expect(platform.writes, isEmpty);
  });
}
