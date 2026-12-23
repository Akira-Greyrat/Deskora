import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart' show using;
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart';

import 'icons_host.dart';
import 'import_path.dart';

final _notify = DynamicLibrary.open('shell32.dll')
    .lookupFunction<
      Void Function(Int32, Uint32, Pointer, Pointer),
      void Function(int, int, Pointer, Pointer)
    >('SHChangeNotify');

class WindowsIconSettings implements IconSettings {
  WindowsIconSettings(this.allowed);
  final bool Function() allowed;

  void _guard() {
    if (!Platform.isWindows || !allowed()) throw StateError('图标写入尚未通过隔离验收');
  }

  List<String> _keys(String slot) {
    final guid = switch (slot) {
      'system' => '{20D04FE0-3AEA-1069-A2D8-08002B30309D}',
      'network' => '{F02C1A0D-BE21-4350-88B0-7367FC96EF3C}',
      _ => throw const FormatException('系统图标无效'),
    };
    final parent =
        'Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\CLSID\\$guid';
    return [
      '$parent\\DefaultIcon',
      parent,
      p.windows.dirname(parent),
      p.windows.dirname(p.windows.dirname(parent)),
    ];
  }

  void _check(WIN32_ERROR result) {
    if (result != ERROR_SUCCESS) throw OSError('图标注册设置访问失败', result);
  }

  @override
  Map<String, Object?> readSystem(String slot) {
    _guard();
    final keys = _keys(slot);
    return using((arena) {
      final out = arena<Pointer>();
      for (final (depth, path) in keys.indexed) {
        final result = RegOpenKeyEx(
          HKEY_CURRENT_USER,
          arena.pcwstr(path),
          null,
          depth == 0 ? KEY_QUERY_VALUE | KEY_SET_VALUE : KEY_CREATE_SUB_KEY,
          out,
        );
        if (result == ERROR_FILE_NOT_FOUND) continue;
        _check(result);
        final key = HKEY(out.value);
        try {
          if (depth > 0) return {'absentKeys': depth};
          final size = arena<Uint32>(), type = arena<Uint32>();
          final status = RegQueryValueEx(key, null, type, null, size);
          if (status == ERROR_FILE_NOT_FOUND) return <String, Object?>{};
          _check(status);
          if (size.value > 65536) throw const FormatException('注册设置过大');
          final data = arena<Uint8>(size.value + 1);
          _check(RegQueryValueEx(key, null, type, data, size));
          return {
            'type': type.value,
            'bytes': base64Encode(data.asTypedList(size.value)),
          };
        } finally {
          RegCloseKey(key);
        }
      }
      throw StateError('找不到可写的用户资源管理器配置');
    });
  }

  @override
  void writeSystem(String slot, Map<String, Object?> value) {
    _guard();
    final keys = _keys(slot);
    using((arena) {
      final out = arena<Pointer>();
      final path = arena.pcwstr(keys.first);
      if (value['bytes'] case final String raw) {
        final bytes = base64Decode(raw);
        final data = arena<Uint8>(bytes.length + 1);
        data.asTypedList(bytes.length).setAll(0, bytes);
        _check(
          RegCreateKeyEx(
            HKEY_CURRENT_USER,
            path,
            null,
            REG_OPTION_NON_VOLATILE,
            KEY_SET_VALUE,
            null,
            out,
            null,
          ),
        );
        final key = HKEY(out.value);
        try {
          _check(
            RegSetValueEx(
              key,
              null,
              REG_VALUE_TYPE(value['type'] as int),
              data,
              bytes.length,
            ),
          );
        } finally {
          RegCloseKey(key);
        }
        return;
      }

      final open = RegOpenKeyEx(
        HKEY_CURRENT_USER,
        path,
        null,
        KEY_SET_VALUE,
        out,
      );
      if (open != ERROR_FILE_NOT_FOUND) {
        _check(open);
        final key = HKEY(out.value);
        try {
          final result = RegDeleteValue(key, null);
          if (result != ERROR_FILE_NOT_FOUND) _check(result);
        } finally {
          RegCloseKey(key);
        }
      }
      // Remove only empty keys introduced by this operation.
      final count = value['absentKeys'] as int? ?? 0;
      if (count >= keys.length) throw const FormatException('无效的注册设置快照');
      for (final name in keys.take(count)) {
        final sub = arena.pcwstr(name);
        final status = RegOpenKeyEx(
          HKEY_CURRENT_USER,
          sub,
          null,
          KEY_READ,
          out,
        );
        if (status == ERROR_FILE_NOT_FOUND) continue;
        _check(status);
        final key = HKEY(out.value);
        try {
          final children = arena<Uint32>(), values = arena<Uint32>();
          _check(
            RegQueryInfoKey(
              key,
              null,
              null,
              children,
              null,
              null,
              values,
              null,
              null,
              null,
              null,
            ),
          );
          if (children.value != 0 || values.value != 0) break;
        } finally {
          RegCloseKey(key);
        }
        _check(RegDeleteKey(HKEY_CURRENT_USER, sub));
      }
    });
  }

  @override
  int attributes(String path, {required bool directory}) {
    _guard();
    return using((arena) {
      if (!RegExp(r'^[A-Za-z]:\\').hasMatch(path) ||
          path.substring(2).contains(':') ||
          path.contains('\x00') ||
          isLinkedImportPath(path) ||
          GetDriveType(arena.pcwstr(p.rootPrefix(path))) != DRIVE_FIXED) {
        throw const FormatException('仅支持本机固定磁盘中的普通文件和目录');
      }
      // OPEN_EXISTING probes the current user's access without modifying data.
      final result = CreateFile(
        arena.pcwstr(path),
        FILE_WRITE_ATTRIBUTES |
            (directory ? FILE_ADD_FILE : FILE_WRITE_DATA) |
            FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        null,
        OPEN_EXISTING,
        FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
        null,
      );
      if (result.value == INVALID_HANDLE_VALUE) {
        throw OSError('目标不可写', result.error);
      }
      try {
        final info = arena<BY_HANDLE_FILE_INFORMATION>();
        final read = GetFileInformationByHandle(result.value, info);
        if (!read.value) throw OSError('属性读取失败', read.error);
        final flags = info.ref.dwFileAttributes;
        if ((flags & 16 != 0) != directory ||
            flags & ~0xb7 != 0 ||
            (!directory && (info.ref.nNumberOfLinks != 1 || flags & 1 != 0))) {
          throw const FormatException('不是可还原的普通目标');
        }
        return flags;
      } finally {
        CloseHandle(result.value);
      }
    });
  }

  @override
  void setAttributes(String path, int flags) {
    _guard();
    using((arena) {
      final result = SetFileAttributes(
        arena.pcwstr(path),
        FILE_FLAGS_AND_ATTRIBUTES(flags & ~16 == 0 ? 128 : flags & ~16),
      );
      if (!result.value) throw OSError('无法设置属性', result.error);
    });
  }

  @override
  Map<String, Object?> shortcut(String path, {String? icon}) {
    _guard();
    if (p.extension(path).toLowerCase() != '.lnk') {
      throw const FormatException('请选择 .lnk 文件');
    }
    attributes(path, directory: false);
    return using((arena) {
      final link = createInstance<IShellLink>(ShellLink);
      try {
        final file = IPersistFile.from(link);
        try {
          final name = arena.pcwstr(path);
          file.load(name, STGM_READ);
          const capacity = 32768;
          final target = arena.pwstrBuffer(capacity);
          final work = arena.pwstrBuffer(capacity);
          final args = arena.pwstrBuffer(capacity);
          final image = arena.pwstrBuffer(capacity);
          final index = arena<Int32>();
          // SLGP_RAWPATH reads the stored target. Never resolve or launch it.
          link.getPath(target, capacity, nullptr, 4);
          link.getWorkingDirectory(work, capacity);
          link.getArguments(args, capacity);
          if (target.toDartString().isEmpty) {
            throw const FormatException('无文件目标的快捷方式不支持编辑');
          }
          if (icon != null) {
            link.setIconLocation(arena.pcwstr(icon), 0);
            file.save(name, true);
          }
          link.getIconLocation(image, capacity, index);
          return {
            'target': target.toDartString(),
            'workdir': work.toDartString(),
            'arguments': args.toDartString(),
            'icon': image.toDartString(),
            'index': index.value,
          };
        } finally {
          file.release();
        }
      } finally {
        link.release();
      }
    });
  }

  @override
  void refresh(String? path) {
    _guard();
    if (path == null) {
      _notify(0x08000000, 0, nullptr, nullptr); // SHCNE_ASSOCCHANGED
    } else {
      // SHCNE_UPDATEITEM, SHCNF_PATHW
      using((arena) => _notify(0x2000, 5, arena.pcwstr(path).cast(), nullptr));
    }
  }
}
