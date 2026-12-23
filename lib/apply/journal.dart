import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../library/store.dart';
import '../windows/import_path.dart' show windowsFileAttributes;
import 'module.dart';
import 'planner.dart';

typedef JournalStep = ({
  bool readable,
  String state,
  Snap before,
  Snap? after,
  Map<String, String> activeAssets,
  Map<String, Map<String, Object?>> metadata,
});
typedef JournalRecord = ({String state, Plan plan, List<JournalStep> steps});

class Journal {
  Journal(this.library, this.host);
  final Library library;
  final Host host;

  Future<String> begin(Plan plan) async {
    if (!plan.canApply) throw StateError('计划不可应用');
    final directory = await library.backups.createTemp('tx-');
    final id = p.basename(directory.path);
    final planJson = jsonEncode({
      'steps': [for (final step in plan.steps) step.toJson()],
      'conflicts': plan.conflicts,
    });
    return library.journalCapture(id, planJson, () async {
      final active = Directory(p.join(library.active.path, id));
      _checkPath(active.path);
      if (await active.exists()) {
        throw FileSystemException('活动目录已存在', active.path);
      }
      await active.create();
      final snapshots = <String>[];
      final staged = <String, String>{};
      for (final (index, step) in plan.steps.indexed) {
        final target = step.target;
        final snap = await host.platform.capture(target);
        final files = <String, String>{};
        final metadata = <String, Map<String, Object?>>{};
        for (final path in {
          ...target.fileRefs,
          ...snap.files.keys,
          ...snap.backupOnlyFiles,
        }) {
          final dest = File(
            p.join(directory.path, 'files', '$index', '${files.length}'),
          );
          metadata[path] = await _copy(File(path), dest);
          files[path] = dest.path;
        }
        final assets = <String, String>{};
        for (final asset in target.assets) {
          if (!staged.containsKey(asset)) {
            final source = library.resolve(asset);
            final dest = File(p.join(active.path, p.basename(source.path)));
            await _copy(source, dest, expected: asset);
            staged[asset] = dest.path;
          }
          assets[asset] = staged[asset]!;
        }
        final json = jsonEncode({
          ...snap.toJson(),
          'files': files,
          'metadata': metadata,
          'activeAssets': assets,
        });
        snapshots.add(json);
        await _writeAtomic(File(p.join(directory.path, '$index.json')), json);
      }
      final manifest = File(p.join(library.active.path, 'journal-$id.json'));
      final text = jsonEncode({'id': id, 'plan': planJson, 'assets': staged});
      await _writeAtomic(manifest, text);
      if (await manifest.readAsString() != text) throw StateError('活动清单损坏');
      final verified = <JournalStep>[];
      for (final (index, json) in snapshots.indexed) {
        verified.add(await _read(id, index, json, 'captured', null));
      }
      library.journalPrepare(id, [
        for (final (i, s) in plan.steps.indexed)
          (
            target: s.target.id,
            expected: jsonEncode(s.target.toJson()),
            before: snapshots[i],
            assets: s.target.assets,
            files: verified[i].before.files.keys.toSet(),
          ),
      ]);
      return id;
    });
  }

  Future<void> mark(String id, int step, String state, {Snap? after}) async {
    // Recheck every step immediately before entering a write. Recording
    // rollback must remain possible even if another step is unreadable.
    if (state == 'started') {
      final record = await load(id);
      final manifest = File(p.join(library.active.path, 'journal-$id.json'));
      _checkPath(manifest.path);
      final plan = jsonEncode({
        'steps': [for (final step in record.plan.steps) step.toJson()],
        'conflicts': record.plan.conflicts,
      });
      final assets = {for (final s in record.steps) ...s.activeAssets};
      final expected = jsonEncode({'id': id, 'plan': plan, 'assets': assets});
      if (await manifest.readAsString() != expected) {
        throw FileSystemException('活动清单损坏或缺少已校验资源', manifest.path);
      }
    }
    library.journalMark(
      id,
      step,
      state,
      after == null ? null : jsonEncode(after.toJson()),
    );
  }

  Future<List<String>> unfinished() => library.journalUnfinished();

  Future<JournalRecord> load(String id, {bool recovery = false}) async {
    final record = library.journalRead(id);
    if (p.basename(id) != id || id == '..' || id == '.') {
      throw StateError('无效事务');
    }
    final data = jsonDecode(record.plan);
    final plan = Plan(
      steps: [for (final step in data['steps']) Step.fromJson(step)],
    );
    if (record.steps.length != plan.steps.length) throw StateError('快照不完整');
    final steps = <JournalStep>[];
    for (final (i, row) in record.steps.indexed) {
      final target = plan.steps[i].target;
      if (row['step'] != i ||
          row['target'] != target.id ||
          !sameData(jsonDecode(row['expected'] as String), target.toJson())) {
        throw StateError('日志目标不匹配');
      }
      try {
        steps.add(
          await _read(
            id,
            i,
            row['before_snap'] as String,
            row['state'] as String,
            row['after_snap'] as String?,
          ),
        );
      } catch (_) {
        if (!recovery) rethrow;
        // Retain the dependency graph only. Never pass unchecked backup paths
        // to an adapter, even when the user requested an overwrite.
        final files = jsonDecode(row['before_snap'] as String)['files'] as Map;
        steps.add((
          readable: false,
          state: row['state'] as String,
          before: Snap(
            exists: false,
            files: {for (final path in files.keys) path as String: ''},
          ),
          after: null,
          metadata: <String, Map<String, Object?>>{},
          activeAssets: <String, String>{},
        ));
      }
    }
    return (
      state: record.state,
      plan: plan,
      steps: List<JournalStep>.unmodifiable(steps),
    );
  }

  Future<JournalStep> _read(
    String id,
    int index,
    String json,
    String state,
    String? after,
  ) async {
    final root = p.join(library.backups.path, id);
    final file = File(p.join(root, '$index.json'));
    _checkPath(file.path);
    if (await file.readAsString() != json) {
      throw FileSystemException('快照损坏', file.path);
    }
    final data = jsonDecode(json) as Map<String, dynamic>;
    final metadata = Map<String, Map<String, Object?>>.from(
      data['metadata'] ?? {},
    );
    final assets = Map<String, String>.from(data['activeAssets'] ?? {});
    final files = Map<String, String>.from(data['files']);
    for (final entry in files.entries.toList()) {
      final path = p.normalize(p.join(root, entry.value));
      if (!p.isWithin(root, path)) throw StateError('备份路径越界');
      files[entry.key] = path;
      await _verify(path, metadata[entry.key]?['sha256'] as String?);
    }
    for (final entry in assets.entries) {
      if (!p.isWithin(p.join(library.active.path, id), entry.value)) {
        throw StateError('资源路径越界');
      }
      await _verify(entry.value, entry.key);
    }
    return (
      readable: true,
      state: state,
      before: Snap.fromJson({...data, 'files': files}),
      after: after == null ? null : Snap.fromJson(jsonDecode(after)),
      metadata: metadata,
      activeAssets: assets,
    );
  }

  static void _checkPath(String path) {
    if (isLinkedImportPath(path)) throw FileSystemException('日志文件不可为链接', path);
  }

  Future<void> _verify(String path, String? expected) async {
    _checkPath(path);
    final hash = await sha256.bind(File(path).openRead()).single;
    if (expected != null && hash.toString() != expected) {
      throw FileSystemException('文件校验失败', path);
    }
  }

  Future<Map<String, Object?>> _copy(
    File source,
    File dest, {
    String? expected,
  }) async {
    _checkPath(source.path);
    _checkPath(dest.path);
    final stat = await source.stat();
    final attributes = windowsFileAttributes(source.path);
    if (stat.type != FileSystemEntityType.file ||
        (Platform.isWindows && attributes == null)) {
      throw FileSystemException('无法读取文件属性', source.path);
    }
    final hash = (await sha256.bind(source.openRead()).single).toString();
    if (expected != null && hash != expected) {
      throw FileSystemException('资源校验失败', source.path);
    }
    await dest.create(recursive: true, exclusive: true);
    final output = await dest.open(mode: FileMode.write);
    try {
      await for (final chunk in source.openRead()) {
        await output.writeFrom(chunk);
      }
      await output.flush();
    } finally {
      await output.close();
    }
    if (await dest.length() != stat.size) {
      throw FileSystemException('文件长度变化', source.path);
    }
    return {
      'sha256': hash,
      'size': stat.size,
      'mode': stat.mode,
      'attributes': attributes,
      'modified': stat.modified.toUtc().toIso8601String(),
      'accessed': stat.accessed.toUtc().toIso8601String(),
      'changed': stat.changed.toUtc().toIso8601String(),
    };
  }

  Future<void> _writeAtomic(File file, String text) async {
    final temporary = File('${file.path}.part');
    _checkPath(temporary.path);
    await temporary.create(exclusive: true);
    await temporary.writeAsString(text, flush: true);
    await temporary.rename(file.path);
  }
}
