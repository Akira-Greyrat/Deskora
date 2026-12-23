import 'dart:io';

import '../library/store.dart';

enum Support { exact, approximate, preview, assisted }

enum ManualReason {
  unselected,
  unsupported,
  unbound,
  permissionDenied,
  buildMismatch,
  unverified,
  preview,
  assisted,
  invalidConfig,
  missingAsset,
}

abstract interface class Module {
  String get id;
  Support detect(Host host);
  Map<String, Object?> parse(Map<String, Object?> data);
  List<Target> targets(Host host, Map<String, Object?> data);
  Map<String, Object?> export();
}

/// Values must be JSON-compatible. Binary data may be supplied as a byte list.
/// File references are local to the receiving host and never go into a Bundle.
class Target {
  Target(
    this.id,
    Object? desired, {
    Set<String> assets = const {},
    this.binding,
    Set<String> fileRefs = const {},
    Map<String, String> expectedFileHashes = const {},
    this.manualReason,
    this.field,
  }) : desired = _freeze(desired),
       assets = Set.unmodifiable(assets),
       expectedFileHashes = Map.unmodifiable(expectedFileHashes),
       fileRefs = Set.unmodifiable(fileRefs) {
    for (final e in expectedFileHashes.entries) {
      if (!fileRefs.contains(e.key) ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(e.value)) {
        throw ArgumentError('写后摘要必须是已声明关联文件的 SHA-256');
      }
    }
    if (id.trim().isEmpty) throw ArgumentError.value(id, 'id');
  }

  factory Target.fromJson(Map<String, Object?> json) => Target(
    json['id'] as String,
    json['desired'],
    assets: (json['assets'] as List).cast<String>().toSet(),
    binding: json['binding'] as String?,
    fileRefs: (json['fileRefs'] as List).cast<String>().toSet(),
    expectedFileHashes: Map<String, String>.from(
      json['expectedFileHashes'] as Map? ?? const {},
    ),
    manualReason: switch (json['manualReason']) {
      final String name => ManualReason.values.byName(name),
      _ => null,
    },
    field: json['field'] as String?,
  );

  final String id;
  final Object? desired;
  final Set<String> assets;
  final String? binding;
  final Set<String> fileRefs;

  /// SHA-256 of intended bytes, computed before applying. Unlisted files
  /// must retain their original contents.
  final Map<String, String> expectedFileHashes;
  final ManualReason? manualReason;
  final String? field;

  Map<String, Object?> toJson() => {
    'id': id,
    'desired': desired,
    'assets': assets.toList(),
    'binding': binding,
    'fileRefs': fileRefs.toList(),
    if (expectedFileHashes.isNotEmpty) 'expectedFileHashes': expectedFileHashes,
    'manualReason': manualReason?.name,
    'field': field,
  };
}

/// Before or after state of a target. [files] maps each original file reference
/// to its durable backup reference. [type] records the platform value type.
class Snap {
  Snap({
    required this.exists,
    this.type,
    Object? content,
    Map<String, String> files = const {},
    Set<String> backupOnlyFiles = const {},
  }) : content = _freeze(content),
       files = Map.unmodifiable(files),
       backupOnlyFiles = Set.unmodifiable(backupOnlyFiles);

  factory Snap.fromJson(Map<String, Object?> json) => Snap(
    exists: json['exists'] as bool,
    type: json['type'] as String?,
    content: json['content'],
    files: Map<String, String>.from(json['files'] as Map),
  );

  final bool exists;
  final String? type;
  final Object? content;
  final Map<String, String> files;

  /// Extra paths to back up during preflight. At readback, the adapter
  /// records the current referenced file contents in [content]. The journal
  /// persists the originals as ordinary [files] entries.
  final Set<String> backupOnlyFiles;

  Map<String, Object?> toJson() => {
    'exists': exists,
    'type': type,
    'content': content,
    'files': files,
  };
}

abstract interface class PlatformAdapter {
  Future<Snap> capture(Target target);
  Future<void> write(Target target);
  Future<bool> verify(Target target);
  Future<void> restore(Target target, Snap before);
}

typedef TargetRestriction = ManualReason? Function(Target target);
typedef ModuleRestriction = ManualReason? Function(String moduleId);

class Host {
  Host({
    required this.platform,
    this.build,
    this.profile,
    Map<String, Module Function()> modules = const {},
    Map<String, String> bindings = const {},
    Set<String> capabilities = const {},
    this.library,
    this.restrictTarget,
    this.restrictModule,
  }) : modules = Map.unmodifiable(modules),
       bindings = Map.unmodifiable(bindings),
       capabilities = Set.unmodifiable(capabilities);

  final PlatformAdapter platform;
  final int? build;
  final String? profile;
  final Map<String, Module Function()> modules;
  final Map<String, String> bindings;
  final Set<String> capabilities;
  final Library? library;
  final TargetRestriction? restrictTarget;
  final ModuleRestriction? restrictModule;

  File resolveAsset(String id) {
    final source = library;
    if (source == null) throw ArgumentError.value(id, 'id', '找不到资源库');
    return source.resolve(id);
  }
}

Object? _freeze(Object? value) => switch (value) {
  null || String() || bool() || int() => value,
  final double number when number.isFinite => number,
  final List<Object?> list => List<Object?>.unmodifiable(list.map(_freeze)),
  final Map<String, Object?> map => Map<String, Object?>.unmodifiable({
    for (final entry in map.entries) entry.key: _freeze(entry.value),
  }),
  _ => throw ArgumentError('目标值和快照内容必须可写入 JSON'),
};

/// Compares JSON values without depending on object key order.
bool sameData(Object? left, Object? right) {
  if (left.runtimeType != right.runtimeType && left is num && right is num) {
    return false;
  }
  if (left == right) return true;
  return switch ((left, right)) {
    (final List<Object?> a, final List<Object?> b) =>
      a.length == b.length &&
          a.indexed.every((entry) => sameData(entry.$2, b[entry.$1])),
    (final Map<String, Object?> a, final Map<String, Object?> b) =>
      a.length == b.length &&
          a.keys.every((key) => b.containsKey(key) && sameData(a[key], b[key])),
    _ => false,
  };
}
