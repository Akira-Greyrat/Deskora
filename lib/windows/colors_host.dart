import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart' show using;
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart';

import '../apply/module.dart';
import '../colors/module.dart';

abstract interface class ColorSettings {
  File get theme;
  int? read(String key);
  void replace(String key, int? value);
  Future<void> notify();
}

class ColorRollbackException implements Exception {
  ColorRollbackException(this.cause, Map<String, Object> failures)
    : failures = Map.unmodifiable(failures);
  final Object cause;
  final Map<String, Object> failures;
  @override
  String toString() => '配色操作失败（$cause），回滚未完成（$failures）';
}

class ColorsHost implements PlatformAdapter {
  ColorsHost(this.settings);
  final ColorSettings settings;
  bool accepts(Target t) => t.id == 'colors.personalize';

  Map<String, int> _values(Target t) {
    if (!accepts(t)) throw ArgumentError(t.id);
    final data = ColorModule().parse(t.desired as Map<String, Object?>);
    return data.map(
      (key, value) => MapEntry(key, switch (key) {
        'accent' => _abgr(value as String),
        'transparency' => value == true ? 1 : 0,
        _ => value == true ? 0 : 1,
      }),
    );
  }

  int _abgr(String hex) {
    final rgb = int.parse(hex.substring(1), radix: 16);
    return 0xff000000 | ((rgb & 255) << 16) | (rgb & 0xff00) | (rgb >> 16);
  }

  @override
  Future<Snap> capture(Target target) async {
    final values = _values(target);
    final theme = settings.theme;
    return Snap(
      exists: true,
      type: 'REG_DWORD',
      content: {for (final key in values.keys) key: settings.read(key)},
      files: {if (await theme.exists()) theme.path: theme.path},
    );
  }

  Future<void> _set(Map<String, int?> values) async {
    final before = {for (final key in values.keys) key: settings.read(key)};
    final changed = <String>[];
    try {
      for (final entry in values.entries) {
        if (before[entry.key] == entry.value) continue;
        settings.replace(entry.key, entry.value);
        changed.add(entry.key);
      }
      if (changed.isNotEmpty) await settings.notify();
      if (!values.entries.every((e) => settings.read(e.key) == e.value)) {
        throw StateError('配色回读失败');
      }
    } catch (cause, stack) {
      final failures = <String, Object>{};
      for (final key in changed.reversed) {
        try {
          final current = settings.read(key);
          if (current == before[key]) continue;
          if (current != values[key]) throw StateError('配色已被外部修改');
          settings.replace(key, before[key]);
        } catch (error) {
          failures[key] = error;
        }
      }
      if (changed.isNotEmpty) {
        try {
          await settings.notify();
        } catch (error) {
          failures['notify'] = error;
        }
      }
      if (failures.isNotEmpty) {
        Error.throwWithStackTrace(
          ColorRollbackException(cause, failures),
          stack,
        );
      }
      rethrow;
    }
  }

  @override
  Future<void> write(Target target) => _set(_values(target));
  @override
  Future<bool> verify(Target target) async =>
      _values(target).entries.every((e) => settings.read(e.key) == e.value);
  @override
  Future<void> restore(Target target, Snap before) {
    final values = Map<String, int?>.from(before.content as Map);
    if (before.type != 'REG_DWORD' ||
        !sameData(
          values.keys.toList()..sort(),
          _values(target).keys.toList()..sort(),
        )) {
      throw StateError('配色备份不匹配');
    }
    return _set(values);
  }
}

class WindowsColorSettings implements ColorSettings {
  WindowsColorSettings(this.allowed);
  final bool Function() allowed;
  static const _themes =
      r'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize';
  static const _fields = {
    'systemDark': (_themes, 'SystemUsesLightTheme'),
    'appsDark': (_themes, 'AppsUseLightTheme'),
    'transparency': (_themes, 'EnableTransparency'),
    'accent': (r'Software\Microsoft\Windows\DWM', 'AccentColor'),
  };
  @override
  File get theme => File(
    p.join(
      Platform.environment['LOCALAPPDATA']!,
      'Microsoft',
      'Windows',
      'Themes',
      'Custom.theme',
    ),
  );

  void _check(int code) {
    if (code != ERROR_SUCCESS) throw OSError('配色设置访问失败', code);
  }

  int? _read(HKEY root, String path, String name, {bool optional = false}) =>
      using((arena) {
        final out = arena<Pointer>();
        final opened = RegOpenKeyEx(
          root,
          arena.pcwstr(path),
          null,
          KEY_QUERY_VALUE,
          out,
        );
        if (optional && opened == ERROR_FILE_NOT_FOUND) return null;
        _check(opened);
        final key = HKEY(out.value);
        try {
          final type = arena<Uint32>(),
              size = arena<Uint32>()..value = 4,
              data = arena<Uint32>();
          final code = RegQueryValueEx(
            key,
            arena.pcwstr(name),
            type,
            data.cast(),
            size,
          );
          if (code == ERROR_FILE_NOT_FOUND) return null;
          _check(code);
          if (type.value != REG_DWORD || size.value != 4) {
            throw StateError('非 DWORD 配色设置');
          }
          return data.value;
        } finally {
          RegCloseKey(key);
        }
      });

  void _guard() {
    if (!Platform.isWindows || !allowed()) throw StateError('配色未通过隔离验收');
    using((arena) {
      // HIGHCONTRASTW consists of two DWORDs followed by a pointer.
      final size = 8 + sizeOf<IntPtr>();
      final info = arena<Uint32>(size ~/ 4);
      info[0] = size;
      final result = SystemParametersInfo(
        SPI_GETHIGHCONTRAST,
        size,
        info.cast(),
        SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0),
      );
      if (!result.value || info[1] & 1 != 0) throw StateError('无法排除对比度主题');
    });
    for (final root in [HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE]) {
      for (final name in [
        'NoChangingTheme',
        'NoColorChoice',
        'NoDispAppearancePage',
        'NoChangingColorScheme',
      ]) {
        if ((_read(
                  root,
                  r'Software\Microsoft\Windows\CurrentVersion\Policies\System',
                  name,
                  optional: true,
                ) ??
                0) !=
            0) {
          throw StateError('系统策略限制配色');
        }
      }
    }
  }

  @override
  int? read(String key) {
    _guard();
    final (path, name) = _fields[key]!;
    return _read(HKEY_CURRENT_USER, path, name);
  }

  @override
  void replace(String field, int? value) {
    _guard();
    final (path, name) = _fields[field]!;
    using((arena) {
      final out = arena<Pointer>();
      _check(
        RegOpenKeyEx(
          HKEY_CURRENT_USER,
          arena.pcwstr(path),
          null,
          KEY_SET_VALUE,
          out,
        ),
      );
      final key = HKEY(out.value);
      try {
        if (value == null) {
          final code = RegDeleteValue(key, arena.pcwstr(name));
          if (code != ERROR_FILE_NOT_FOUND) _check(code);
        } else {
          final data = arena<Uint32>()..value = value;
          _check(
            RegSetValueEx(key, arena.pcwstr(name), REG_DWORD, data.cast(), 4),
          );
        }
      } finally {
        RegCloseKey(key);
      }
    });
  }

  @override
  Future<void> notify() async {
    _guard();
    using((arena) {
      final result = SendMessageTimeout(
        HWND_BROADCAST,
        WM_SETTINGCHANGE,
        WPARAM(0),
        LPARAM(arena.pcwstr('ImmersiveColorSet').address),
        SMTO_ABORTIFHUNG,
        2000,
        null,
      );
      if (result.value == 0) throw OSError('无法通知系统配色变更', result.error);
    });
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
}
