import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart' show Arena, using;
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart';

import '../apply/module.dart';
import '../cursor/cursor_module.dart';
import '../cursor/decode.dart';
import '../cursor/roles.dart';
import '../library/store.dart';

const _scheme = '';
const _size = 'CursorBaseSize';
const _source = 'Scheme Source';

class CursorValue {
  CursorValue(this.type, Iterable<int> bytes)
    : bytes = List.unmodifiable(bytes);

  factory CursorValue.string(String value) => CursorValue(REG_SZ, [
    for (final unit in value.codeUnits) ...[unit & 255, unit >> 8],
    0,
    0,
  ]);

  factory CursorValue.dword(int value) => CursorValue(REG_DWORD, [
    for (var shift = 0; shift < 32; shift += 8) (value >> shift) & 255,
  ]);

  factory CursorValue.fromJson(Map raw) => CursorValue(
    REG_VALUE_TYPE(raw['type'] as int),
    (raw['bytes'] as List).cast<int>(),
  );

  final REG_VALUE_TYPE type;
  final List<int> bytes;

  String get text {
    if ((type != REG_SZ && type != REG_EXPAND_SZ) || bytes.length.isOdd) {
      throw const FormatException('指针路径的注册表类型无效');
    }
    final units = <int>[
      for (var i = 0; i < bytes.length; i += 2) bytes[i] | bytes[i + 1] << 8,
    ];
    final end = units.indexOf(0);
    return String.fromCharCodes(end < 0 ? units : units.take(end));
  }

  Map<String, Object?> toJson() => {'type': type, 'bytes': bytes};
}

abstract interface class CursorSettings {
  Map<String, CursorValue?> read(Set<String> names);
  void write(Map<String, CursorValue?> replacements);
  void reload();
  String resolvePath(CursorValue value);
}

class CursorHost implements PlatformAdapter {
  CursorHost(this.library, this.settings);

  final Library library;
  final CursorSettings settings;

  bool accepts(Target target) => target.id == CursorModule.targetId;

  Map<String, String> _roles(Target target) {
    if (!accepts(target)) throw ArgumentError.value(target.id);
    final data = target.desired;
    return parseCursorRoles(
      data is Map && data.containsKey('roles') ? data['roles'] : data,
    );
  }

  int? _baseSize(Target target) {
    final data = target.desired;
    return data is Map && data.containsKey('size')
        ? checkedCursorSize(data['size'])
        : null;
  }

  File _destination(String id) {
    final extension = p.extension(library.resolve(id).path);
    if (cursorExtension('cursor$extension') == null) {
      throw const FormatException('资源不是指针');
    }
    return File(p.join(library.active.path, 'cursors', '$id$extension'));
  }

  Set<String> _names(Target t) => {
    _scheme,
    _source,
    if (_baseSize(t) != null) _size,
    ..._roles(t).keys,
  };

  Map<String, Object?> _json(Map<String, CursorValue?> values) => {
    for (final entry in values.entries) entry.key: entry.value?.toJson(),
  };

  Future<String> _digest(String path) async {
    if (isLinkedImportPath(path)) throw FileSystemException('指针文件不可为链接', path);
    return (await sha256.bind(File(path).openRead()).single).toString();
  }

  @override
  Future<Snap> capture(Target target) async {
    final roles = _roles(target);
    final managed = {for (final id in roles.values) _destination(id).path};
    final values = settings.read(_names(target));
    final hashes = <String, String>{};
    final files = <String, String>{};
    final backupOnlyFiles = <String>{};
    for (final role in roles.keys) {
      final value = values[role];
      if (value == null || value.text.isEmpty) continue;
      final path = settings.resolvePath(value);
      if (managed.contains(path)) {
        // The journal must retain this original even when the new scheme
        // references the same file. Readback compares it through content
        // because a newly published managed file is also a valid reference.
        backupOnlyFiles.add(path);
        hashes[path] = await File(path).exists()
            ? await _digest(path)
            : 'missing';
      } else {
        files[path] = path;
        hashes[path] = await _digest(path);
      }
    }
    return Snap(
      exists: true,
      type: 'cursor-registry',
      content: {'values': _json(values), 'hashes': hashes},
      files: files,
      backupOnlyFiles: backupOnlyFiles,
    );
  }

  Map<String, CursorValue> _desired(Target target, Map<String, String> roles) =>
      {
        if (_baseSize(target) case final size?) _size: CursorValue.dword(size),
        _scheme: CursorValue.string(''),
        _source: CursorValue.dword(0),
        for (final entry in roles.entries)
          entry.key: CursorValue.string(_destination(entry.value).path),
      };

  Future<void> _publish(File dest, List<int> bytes, String expected) async {
    if (isLinkedImportPath(dest.path)) {
      throw FileSystemException('持久化路径不可为链接', dest.path);
    }
    if (!await dest.exists()) {
      final staging = await dest.parent.createTemp('.incoming-');
      try {
        final staged = await File(p.join(staging.path, p.basename(dest.path)))
            .writeAsBytes(bytes, flush: true);
        if (Platform.isWindows) {
          using((arena) {
            final result = MoveFile(
              arena.pcwstr(staged.path),
              arena.pcwstr(dest.path),
            );
            if (!result.value &&
                result.error != ERROR_ALREADY_EXISTS &&
                result.error != ERROR_FILE_EXISTS) {
              throw OSError('发布持久化指针失败', result.error);
            }
          });
        } else {
          await staged.rename(dest.path);
        }
      } finally {
        await staging.delete(recursive: true);
      }
    }
    if (await _digest(dest.path) != expected) {
      throw FileSystemException('持久化指针摘要不符', dest.path);
    }
  }

  Future<void> _persist(String id) async {
    final dest = _destination(id);
    final bytes = readCursorAsset(library.resolve(id), id);
    await decodeCursorPreview(bytes);
    if (isLinkedImportPath(dest.path)) {
      throw FileSystemException('持久化路径不可为链接', dest.path);
    }
    await dest.parent.create(recursive: true);
    await _publish(dest, bytes, id);
  }

  void _replace(Map<String, CursorValue?> values) {
    final before = settings.read(values.keys.toSet());
    try {
      settings.write(values);
      settings.reload();
      _checkValues(values);
    } catch (_) {
      settings.write(before);
      settings.reload();
      _checkValues(before);
      rethrow;
    }
  }

  void _checkValues(Map<String, CursorValue?> expected) {
    if (!sameData(
      _json(settings.read(expected.keys.toSet())),
      _json(expected),
    )) {
      throw StateError('指针注册表回读不匹配');
    }
  }

  @override
  Future<void> write(Target target) async {
    final roles = _roles(target);
    for (final id in roles.values.toSet()) {
      await _persist(id);
    }
    _replace(_desired(target, roles));
  }

  @override
  Future<bool> verify(Target target) async {
    final roles = _roles(target);
    final desired = _desired(target, roles);
    final actual = await capture(target);
    final expected = {
      'values': _json(desired),
      'hashes': {for (final id in roles.values) _destination(id).path: id},
    };
    return sameData(expected, actual.content);
  }

  @override
  Future<void> restore(Target target, Snap before) async {
    final names = _names(target);
    final data = before.content as Map;
    final values = data['values'] as Map;
    if (before.type != 'cursor-registry' ||
        names.length != values.length ||
        !names.every(values.containsKey)) {
      throw const FormatException('指针快照无效');
    }
    final hashes = Map<String, String>.from(data['hashes'] as Map);
    final missing = <String, String>{};
    for (final entry in hashes.entries) {
      if (!await File(entry.key).exists() &&
          before.files.containsKey(entry.key)) {
        missing[entry.key] = entry.value;
      } else if (await _digest(entry.key) != entry.value) {
        throw FileSystemException('原指针文件内容已改变', entry.key);
      }
    }
    for (final entry in missing.entries) {
      final backup = before.files[entry.key]!;
      if (await _digest(backup) != entry.value) {
        throw FileSystemException('原指针备份摘要不符', backup);
      }
      await _publish(
        File(entry.key),
        await File(backup).readAsBytes(),
        entry.value,
      );
    }
    _replace({
      for (final name in names)
        name: values[name] == null
            ? null
            : CursorValue.fromJson(values[name] as Map),
    });
  }
}

class WindowsCursorSettings implements CursorSettings {
  WindowsCursorSettings(this._canWrite);

  final bool Function() _canWrite;

  void _requireWindows({bool write = false}) {
    if (!Platform.isWindows || (write && !_canWrite())) {
      throw StateError('当前环境未获准写入指针设置');
    }
  }

  void _check(WIN32_ERROR result, String operation) {
    if (result != ERROR_SUCCESS) throw OSError(operation, result);
  }

  T _open<T>(REG_SAM_FLAGS access, T Function(HKEY, Arena) operation) {
    _requireWindows();
    return using((arena) {
      final key = arena<Pointer>();
      _check(
        RegOpenKeyEx(
          HKEY_CURRENT_USER,
          arena.pcwstr(r'Control Panel\Cursors'),
          null,
          access,
          key,
        ),
        '打开指针设置失败',
      );
      try {
        return operation(HKEY(key.value), arena);
      } finally {
        RegCloseKey(HKEY(key.value));
      }
    });
  }

  CursorValue? _read(HKEY key, Arena arena, String name) {
    final label = arena.pcwstr(name);
    final size = arena<Uint32>();
    final type = arena<Uint32>();
    final result = RegQueryValueEx(key, label, type, null, size);
    if (result == ERROR_FILE_NOT_FOUND) return null;
    _check(result, '读取指针值长度失败');
    if (size.value > 32768) throw const FormatException('指针注册表值过长');
    final data = arena<Uint8>(size.value + 1);
    _check(RegQueryValueEx(key, label, type, data, size), '读取指针值失败');
    return CursorValue(
      REG_VALUE_TYPE(type.value),
      data.asTypedList(size.value),
    );
  }

  @override
  Map<String, CursorValue?> read(Set<String> names) => _open(
    KEY_QUERY_VALUE,
    (key, arena) => {for (final name in names) name: _read(key, arena, name)},
  );

  @override
  void write(Map<String, CursorValue?> replacements) {
    _requireWindows(write: true);
    _open(KEY_SET_VALUE, (key, arena) {
      for (final entry in replacements.entries) {
        final label = arena.pcwstr(entry.key);
        final value = entry.value;
        if (value == null) {
          final result = RegDeleteValue(key, label);
          if (result != ERROR_FILE_NOT_FOUND) _check(result, '删除指针值失败');
        } else {
          final data = arena<Uint8>(value.bytes.length + 1);
          data.asTypedList(value.bytes.length).setAll(0, value.bytes);
          _check(
            RegSetValueEx(key, label, value.type, data, value.bytes.length),
            '写入指针值失败',
          );
        }
      }
    });
  }

  @override
  void reload() {
    _requireWindows(write: true);
    final result = SystemParametersInfo(
      SPI_SETCURSORS,
      0,
      null,
      SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0),
    );
    if (!result.value) throw OSError('刷新系统指针失败', result.error);
  }

  @override
  String resolvePath(CursorValue value) {
    final environment = {
      for (final entry in Platform.environment.entries)
        entry.key.toUpperCase(): entry.value,
    };
    final expanded = value.type == REG_EXPAND_SZ
        ? value.text.replaceAllMapped(
            RegExp(r'%([^%]+)%'),
            (part) => environment[part[1]!.toUpperCase()] ?? part[0]!,
          )
        : value.text;
    final windows = environment['SYSTEMROOT'];
    final path = p.windows.isAbsolute(expanded)
        ? expanded
        : windows != null && p.windows.basename(expanded) == expanded
        ? p.windows.join(windows, 'Cursors', expanded)
        : '';
    if (!RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path) ||
        path.substring(2).contains(':')) {
      throw const FormatException('指针路径不是本机绝对路径');
    }
    return p.windows.normalize(path);
  }
}
