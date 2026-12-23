import 'dart:io';

import 'package:path/path.dart' as p;

import '../packages/format.dart';
import 'module.dart';

const moduleOrder = ['colors', 'wallpaper', 'icons', 'sounds', 'ime', 'cursor'];

class Manual {
  const Manual(this.moduleId, this.reason, {this.field, this.targetId});

  final String moduleId;
  final ManualReason reason;
  final String? field;
  final String? targetId;
}

class Step {
  Step(this.target, Set<String> modules) : modules = Set.unmodifiable(modules);

  factory Step.fromJson(Map<String, Object?> json) => Step(
    Target.fromJson(Map<String, Object?>.from(json['target'] as Map)),
    (json['modules'] as List).cast<String>().toSet(),
  );

  final Target target;
  final Set<String> modules;

  Map<String, Object?> toJson() => {
    'target': target.toJson(),
    'modules': modules.toList(),
  };
}

String windowsFileKey(String path) => p.windows
    .normalize(p.windows.join(Directory.current.path, path))
    .toLowerCase();

/// A shared read-only reference is safe. A writer needs exclusive ownership
/// because every target is backed up before the first write.
Set<String> fileWriteConflicts(List<Step> steps, {List<Snap>? captured}) {
  final users = <String, Set<String>>{};
  final writes = <String>{};
  for (final (index, step) in steps.indexed) {
    final target = step.target;
    writes.addAll(target.expectedFileHashes.keys.map(windowsFileKey));
    for (final path in {...target.fileRefs, ...?captured?[index].files.keys}) {
      (users[windowsFileKey(path)] ??= <String>{}).add(target.id);
    }
  }
  return {
    for (final path in writes)
      if (users[path]!.length > 1) ...users[path]!,
  };
}

class Plan {
  Plan({
    required Iterable<Step> steps,
    this.refresh,
    this.source,
    Iterable<String> conflicts = const [],
    Iterable<Manual> manual = const [],
    Map<String, Module> modules = const {},
  }) : steps = List.unmodifiable(steps),

       manual = List.unmodifiable(manual),
       modules = Map.unmodifiable(modules) {
    this.conflicts = List.unmodifiable({
      ...conflicts,
      ...fileWriteConflicts(this.steps),
    });
  }

  final Plan Function()? refresh;
  final ({Bundle bundle, Set<String> selected})? source;
  final List<Step> steps;
  late final List<String> conflicts;
  final List<Manual> manual;
  final Map<String, Module> modules;

  bool get canApply => conflicts.isEmpty && steps.isNotEmpty;

  /// [activeModules] is the ownership remaining before this restore operation.
  /// Pass its persisted value after a previous partial restore.
  List<Step> stepsForRestore(
    Set<String> selected, {
    Set<String>? activeModules,
  }) {
    return [
      for (final step in steps.reversed)
        if (_canRestore(step, selected, activeModules)) step,
    ];
  }
}

bool _canRestore(Step step, Set<String> selected, Set<String>? activeModules) {
  final owners = activeModules == null
      ? step.modules
      : step.modules.intersection(activeModules);
  return owners.isNotEmpty && selected.containsAll(owners);
}

Plan prepare(Bundle bundle, Set<String> selected, Host host) {
  final steps = <String, Step>{};
  final conflicts = <String>{};
  final manual = <Manual>[];
  final modules = <String, Module>{};
  final ids = {...bundle.modules.keys, ...bundle.skippedModules.keys};
  final otherIds = ids.difference(moduleOrder.toSet()).toList()..sort();

  for (final id in [...moduleOrder.where(ids.contains), ...otherIds]) {
    final config = bundle.modules[id];
    final factory = host.modules[id];
    if (!selected.contains(id)) {
      manual.add(Manual(id, ManualReason.unselected));
      continue;
    }
    if (config == null || factory == null) {
      manual.add(Manual(id, ManualReason.unsupported));
      continue;
    }

    final module = factory();
    if (module.id != id) throw StateError('模块工厂返回了不匹配的标识');
    late final Map<String, Object?> parsed;
    try {
      parsed = module.parse(config);
    } on FormatException {
      manual.add(Manual(id, ManualReason.invalidConfig));
      continue;
    } on ArgumentError {
      manual.add(Manual(id, ManualReason.invalidConfig));
      continue;
    }
    modules[id] = module;

    final block = host.restrictModule?.call(id);
    if (block != null) {
      manual.add(Manual(id, block));
      continue;
    }
    if (!host.capabilities.containsAll(bundle.requires[id] ?? const [])) {
      manual.add(Manual(id, ManualReason.unverified));
      continue;
    }
    switch (module.detect(host)) {
      case Support.preview:
        manual.add(Manual(id, ManualReason.preview));
        continue;
      case Support.assisted:
        manual.add(Manual(id, ManualReason.assisted));
        continue;
      case Support.exact || Support.approximate:
        break;
    }

    for (final target in module.targets(host, parsed)) {
      final reason = _restriction(target, bundle, host);
      if (reason != null) {
        manual.add(
          Manual(id, reason, field: target.field, targetId: target.id),
        );
        continue;
      }
      if (conflicts.contains(target.id)) continue;
      final previous = steps[target.id];
      if (previous == null) {
        steps[target.id] = Step(target, {id});
        continue;
      }
      if (!sameData(previous.target.desired, target.desired) ||
          previous.target.fileRefs
              .intersection(target.fileRefs)
              .any(
                (path) =>
                    previous.target.expectedFileHashes[path] !=
                    target.expectedFileHashes[path],
              )) {
        conflicts.add(target.id);
        steps.remove(target.id);
        continue;
      }
      steps[target.id] = Step(
        Target(
          target.id,
          target.desired,
          binding: previous.target.binding ?? target.binding,
          assets: {...previous.target.assets, ...target.assets},
          fileRefs: {...previous.target.fileRefs, ...target.fileRefs},
          expectedFileHashes: {
            ...previous.target.expectedFileHashes,
            ...target.expectedFileHashes,
          },
        ),
        {...previous.modules, id},
      );
    }
  }

  return Plan(
    source: (bundle: bundle, selected: Set<String>.unmodifiable(selected)),
    steps: steps.values,
    conflicts: conflicts,
    manual: manual,
    modules: modules,
  );
}

ManualReason? _restriction(Target target, Bundle bundle, Host host) {
  if (target.manualReason case final reason?) return reason;
  if (target.binding case final binding?) {
    if (host.bindings[binding]?.trim().isNotEmpty != true) {
      return ManualReason.unbound;
    }
  }
  final blocked = host.restrictTarget?.call(target);
  if (blocked != null) return blocked;

  for (final id in target.assets) {
    if (!bundle.assets.contains(id)) return ManualReason.missingAsset;
    try {
      host.resolveAsset(id);
    } on ArgumentError {
      return ManualReason.missingAsset;
    } on FileSystemException {
      return ManualReason.missingAsset;
    }
  }
  return null;
}
