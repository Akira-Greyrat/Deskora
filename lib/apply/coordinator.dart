import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'journal.dart';
import 'module.dart';
import 'planner.dart';

class Result {
  const Result(
    this.status, {
    this.id,
    this.remaining = const {},
    this.conflicts = const {},
    this.details = const {},
  });
  final String status;
  final String? id;
  final Set<String> remaining, conflicts;
  final Map<String, String> details;
}

class Coordinator {
  Coordinator(this.journal);
  final Journal journal;
  Host get host => journal.host;
  PlatformAdapter get adapter => host.platform;
  static bool _busy = false;
  Future<Result> _locked(Future<Result> Function() action) async {
    if (_busy) return const Result('busy');
    _busy = true;
    RandomAccessFile? lock;
    try {
      final path = p.join(journal.library.backups.path, 'apply.lock');
      try {
        lock = await File(path).open(mode: FileMode.append);
        await lock.lock(FileLock.exclusive);
      } on FileSystemException {
        return const Result('busy');
      }
      return await action();
    } catch (_) {
      return const Result('failed');
    } finally {
      try {
        await lock?.close();
      } finally {
        _busy = false;
      }
    }
  }

  List<String> get history => journal.library.journalHistory();
  Future<List<String>> recoverable() async =>
      journal.library.pendingJournalIds();

  Future<Result> forget(String id) => _locked(() async {
    journal.library.forgetJournal(id);
    return Result(history.contains(id) ? 'blocked' : 'removed');
  });

  bool _blocked(Step s) =>
      s.modules.isEmpty ||
      s.modules.any((m) => host.restrictModule?.call(m) != null) ||
      host.restrictTarget?.call(s.target) != null ||
      s.target.manualReason != null;
  Future<Result> apply(Plan plan) => _locked(() async {
    final source = plan.source;
    // Detached plans are only supported by isolated, adapter-only hosts.
    if (source == null &&
        (host.library != null ||
            host.restrictModule != null ||
            host.modules.isNotEmpty)) {
      return const Result('changed');
    }
    final checked = source == null
        ? (plan.refresh?.call() ?? plan)
        : prepare(source.bundle, source.selected, host);
    if (!checked.canApply ||
        checked.steps.any(_blocked) ||
        !sameData(_summary(plan), _summary(checked))) {
      return const Result('changed');
    }
    final id = await journal.begin(checked);
    try {
      final record = await journal.load(id);
      final blocked = fileWriteConflicts(
        checked.steps,
        captured: [for (final snap in record.steps) snap.before],
      );
      if (blocked.isNotEmpty) {
        for (final (index, _) in checked.steps.indexed) {
          await journal.mark(id, index, 'restored');
        }
        return Result('changed', id: id, conflicts: blocked);
      }
      final written = <Snap>[];
      for (final (i, s) in checked.steps.indexed) {
        final t = s.target;
        final snap = record.steps[i];
        if (!await _original(t, snap)) throw StateError('备份后目标改变');
        await journal.mark(id, i, 'started');
        // Marking revalidates all backups and assets. The live target may
        // have changed in that time, before we attempted any write.
        try {
          if (!await _original(t, snap)) throw StateError('备份后目标改变');
        } catch (_) {
          await journal.mark(id, i, 'restored');
          rethrow;
        }
        await adapter.write(t);
        final after = await _current(t, snap);
        // Only file changes declared before the write can be trusted.
        if (!await adapter.verify(t) ||
            !sameData(after.files, _expectedHashes(t, snap)) ||
            !sameData(after.toJson(), (await _current(t, snap)).toJson())) {
          throw StateError('应用核验失败');
        }
        await journal.mark(id, i, 'applied', after: after);
        written.add(after);
      }
      for (final (i, s) in checked.steps.indexed) {
        if (!await adapter.verify(s.target) ||
            !sameData(
              (await _current(s.target, record.steps[i])).toJson(),
              written[i].toJson(),
            )) {
          throw StateError('复核失败');
        }
        await journal.mark(id, i, 'verified');
      }
      return Result('verified', id: id);
    } catch (_) {
      return _restore(
        id,
        {for (final s in checked.steps) ...s.modules},
        {},
        rollback: true,
      );
    }
  });

  List<Object> _summary(Plan plan) => [
    for (final s in plan.steps) s.toJson(),
    for (final m in plan.manual)
      [m.moduleId, m.field, m.reason.name, m.targetId],
  ];

  Future<Snap> _current(Target t, JournalStep step) async {
    final snap = await adapter.capture(t);
    final hashes = <String, String>{};
    for (final path in {...step.before.files.keys, ...snap.files.keys}) {
      final file = File(path);
      hashes[path] = await file.exists()
          ? (await sha256.bind(file.openRead()).single).toString()
          : 'missing';
    }
    return Snap(
      exists: snap.exists,
      type: snap.type,
      content: snap.content,
      files: hashes,
    );
  }

  Future<bool> _original(Target t, JournalStep step) async =>
      _matches(await _current(t, step), step);
  Map<String, Object?> _expectedHashes(Target target, JournalStep step) => {
    ..._originalHashes(step),
    ...target.expectedFileHashes,
  };
  Map<String, Object?> _originalHashes(JournalStep step) => {
    for (final e in step.metadata.entries) e.key: e.value['sha256'],
  };
  bool _matches(Snap current, JournalStep step) => sameData(current.toJson(), {
    ...step.before.toJson(),
    'files': _originalHashes(step),
  });

  Future<Result> revert(
    String id,
    Set<String> modules, {
    Set<String> overwrite = const {},
    Map<String, String>? reviewed,
  }) => _locked(() => _restore(id, modules, overwrite, reviewed: reviewed));

  Set<String> owners(String id, int index, Step step) =>
      step.modules.difference(journal.library.released(id, index));

  Set<String> _refs(Iterable<String> paths) =>
      paths.map(windowsFileKey).toSet();
  Future<Result> _restore(
    String id,
    Set<String> modules,
    Set<String> overwrite, {
    bool rollback = false,
    Map<String, String>? reviewed,
  }) async {
    final record = await journal.load(id, recovery: true);
    final newer = <String>{}, files = <String>{};
    for (final other in history.takeWhile((key) => key != id)) {
      final r = journal.library.journalRead(other);
      for (final row in r.steps) {
        if ({'captured', 'restored'}.contains(row['state'])) continue;
        newer.add(row['target'] as String);
        files.addAll(
          _refs(
            (jsonDecode(row['before_snap'] as String)['files'] as Map).keys
                .cast<String>(),
          ),
        );
      }
    }
    final remaining = <String>{}, conflicts = <String>{};
    final details = <String, String>{};
    final pending = {
      for (final (i, s) in record.steps.indexed)
        if (s.state != 'restored') i,
    };
    for (final i in pending.toList().reversed) {
      final step = record.plan.steps[i], snap = record.steps[i];
      final t = step.target, key = t.id;
      final active = owners(id, i, step);
      final selected = active.intersection(modules);
      if (snap.state != 'captured' &&
          !rollback &&
          selected.length != active.length) {
        if (selected.isNotEmpty) journal.library.releaseOwners(id, i, selected);
        remaining.add(key);
        continue;
      }
      try {
        if (snap.state != 'captured') {
          final refs = _refs(snap.before.files.keys);
          String? reason;
          if (!snap.readable) {
            reason = '备份或活动文件损坏，请修复后重试';
          } else if (_blocked(step)) {
            reason = '当前环境未验证或无权限';
          } else if (newer.contains(key) ||
              files.intersection(refs).isNotEmpty) {
            reason = '请先还原较新的记录';
          } else if (pending.any(
            (j) =>
                j != i &&
                record.steps[j].state != 'captured' &&
                _refs(record.steps[j].before.files.keys)
                    .intersection(refs)
                    .isNotEmpty,
          )) {
            reason = '共享文件仍有依赖，保留原状';
          } else {
            final current = await _current(t, snap);
            if (!_matches(current, snap)) {
              if (snap.after == null ||
                  !sameData(snap.after!.files, _expectedHashes(t, snap))) {
                reason = '无法确认写后状态';
              } else if (!sameData(current.toJson(), snap.after!.toJson()) &&
                  (!overwrite.contains(key) ||
                      !snap.before.exists ||
                      reviewed != null &&
                          reviewed[key] !=
                              '写后 ${snap.after!.toJson()} → 当前 ${current.toJson()}')) {
                reason = '写后 ${snap.after!.toJson()} → 当前 ${current.toJson()}';
              } else {
                await journal.mark(id, i, 'restoring');
                await adapter.restore(t, snap.before);
                if (!await _original(t, snap)) throw StateError('还原核验失败');
              }
            }
          }
          if (reason != null) {
            remaining.add(key);
            conflicts.add(key);
            details[key] = reason;
            if (!{'failed', 'conflict'}.contains(snap.state)) {
              await journal.mark(id, i, 'conflict');
            }
            continue;
          }
        }
        await journal.mark(id, i, 'restored');
        pending.remove(i);
      } catch (_) {
        remaining.add(key);
        details[key] = '还原或核验失败，请检查权限并重试';
        if (!{'failed', 'conflict'}.contains(snap.state)) {
          await journal.mark(id, i, 'failed');
        }
      }
    }
    return Result(
      remaining.isEmpty ? (rollback ? 'rolledBack' : 'restored') : 'partial',
      id: id,
      remaining: remaining,
      conflicts: conflicts,
      details: details,
    );
  }
}
