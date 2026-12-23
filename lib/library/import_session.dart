import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'store.dart';

typedef ImportHandler = Future<ImportResult> Function(File file);

class ImportResult {
  const ImportResult(this.name, this.status, {this.detail});

  final String name;
  final ImportStatus status;
  final String? detail;
}

const _bundleTypes = {'imeskin', 'zyscheme'};
const _cursorTypes = {'cur', 'ani', 'inf', 'zip'};

Future<List<ImportResult>> importPaths(
  Library library,
  Iterable<String> paths, {
  ImportHandler? onBundle,
  ImportHandler? onCursor,
  bool Function()? shouldStop,
  ValueChanged<String>? onFile,
  VoidCallback? onDirectory,
  ValueChanged<ImportResult>? onResult,
}) async {
  final results = <ImportResult>[];

  bool stop() => shouldStop?.call() ?? false;
  void record(ImportResult result) {
    results.add(result);
    onResult?.call(result);
  }

  Future<void> visit(String path) async {
    if (stop()) return;
    final name = p.basename(path);
    try {
      if (isLinkedImportPath(path)) {
        record(ImportResult(name, ImportStatus.unsupported, detail: '已跳过链接'));
        return;
      }
      final type = await FileSystemEntity.type(path, followLinks: false);
      if (type == FileSystemEntityType.directory) {
        onDirectory?.call();
        final count = results.length;
        await for (final child in Directory(path).list(followLinks: false)) {
          if (stop()) return;
          await visit(child.path);
          if (stop()) return;
        }
        if (!stop() && results.length == count) {
          record(ImportResult(name, ImportStatus.missing, detail: '文件夹为空'));
        }
        return;
      }
      if (stop()) return;
      onFile?.call(name);
      if (type != FileSystemEntityType.file) {
        record(
          ImportResult(
            name,
            type == FileSystemEntityType.notFound
                ? ImportStatus.missing
                : ImportStatus.unsupported,
          ),
        );
        return;
      }
      final extension = p.extension(name).replaceFirst('.', '').toLowerCase();
      final handler = _bundleTypes.contains(extension)
          ? onBundle
          : _cursorTypes.contains(extension)
          ? onCursor
          : null;
      final file = File(path);
      if (handler == null) {
        await library.ingest(file);
        record(ImportResult(name, ImportStatus.success));
      } else {
        record(await handler(file));
      }
    } on LibraryImportException catch (error) {
      record(ImportResult(name, error.status));
    } on FormatException {
      record(ImportResult(name, ImportStatus.corrupt));
    } on FileSystemException {
      record(ImportResult(name, ImportStatus.missing, detail: '无法读取或保存文件'));
    }
  }

  for (final path in paths) {
    if (stop()) break;
    await visit(p.normalize(p.absolute(path)));
  }
  return results;
}

typedef ImportProgress = ({
  String name,
  int done,
  int success,
  int? total,
  bool stopping,
});

/// One job per desktop session. Paging between the catalog and other editors
/// does not start a second job or lose the completion summary.
class ImportSession extends ChangeNotifier {
  final progress = ValueNotifier<ImportProgress>((
    name: '',
    done: 0,
    total: null,
    success: 0,
    stopping: false,
  ));
  bool busy = false, stopped = false, _disposed = false, _stop = false;
  Timer? _refresh;
  String? _singlePath;
  int revision = 0, success = 0;
  String? failure;
  List<ImportResult> results = const [];

  bool shouldOpen(File file) =>
      !_disposed && !_stop && file.path == _singlePath;

  void cancel() {
    if (!busy || _disposed || _stop) return;
    _stop = true;
    _refresh?.cancel();
    final current = progress.value;
    progress.value = (
      name: current.name,
      done: current.done,
      total: current.total,
      success: current.success,
      stopping: true,
    );
  }

  Future<void> start(
    Library library,
    Future<Iterable<String>> Function() select, {
    ImportHandler? onBundle,
    ImportHandler? onCursor,
  }) async {
    if (busy || _disposed) return;
    busy = true;
    _stop = false;
    failure = null;
    progress.value = (
      name: '',
      done: 0,
      success: 0,
      total: null,
      stopping: false,
    );
    notifyListeners();
    final completed = <ImportResult>[];
    var accepted = false;
    try {
      final paths = (await select()).toList();
      if (paths.isEmpty || _disposed || _stop) return;
      accepted = true;
      success = 0;
      results = const [];
      _singlePath = paths.length == 1
          ? p.normalize(p.absolute(paths.single))
          : null;
      int? total = paths.length;
      String latest = '';
      void publish() {
        if (_disposed || _stop) return;
        progress.value = (
          name: latest,
          done: completed.length,
          success: success,
          total: total,
          stopping: false,
        );
      }

      // Keep long-running files visible even if their read began immediately
      // after a previous update. Do not animate the whole window while idle.
      void schedule() {
        if (_disposed || _stop || (_refresh?.isActive ?? false)) return;
        _refresh = Timer(const Duration(milliseconds: 100), publish);
      }

      await importPaths(
        library,
        paths,
        onBundle: onBundle,
        onCursor: onCursor,
        shouldStop: () => _stop,
        onDirectory: () => total = null,
        onFile: (name) {
          latest = name;
          if (_refresh == null) publish();
          schedule();
        },
        onResult: (result) {
          completed.add(result);
          if (result.status == ImportStatus.success) success++;
          schedule();
        },
      );
    } on Exception {
      failure = accepted ? '导入中断，已完成的项目仍保留。请检查资源库和磁盘空间。' : '无法读取所选路径，请重试。';
    } finally {
      busy = false;
      _refresh?.cancel();
      _refresh = null;
      _singlePath = null;
      if (accepted) {
        stopped = _stop;
        results = List.unmodifiable(completed);
        revision++;
      }
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _refresh?.cancel();
    _stop = true;
    _disposed = true;
    progress.dispose();
    super.dispose();
  }
}
