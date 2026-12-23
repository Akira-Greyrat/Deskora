import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart' show using, Arena;
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart';

import '../apply/module.dart';
import '../library/store.dart';
import '../wallpaper/module.dart';

typedef WallpaperState = ({Map<String, String> paths, String fit});

abstract interface class WallpaperSettings {
  WallpaperState read();
  void image(String identity, String path);
  void position(String fit);
}

class WallpaperHost implements PlatformAdapter {
  WallpaperHost(this.library, this.settings);
  final Library library;
  final WallpaperSettings settings;
  bool accepts(Target t) => t.id == WallpaperModule.targetId;

  WallpaperState _read(Target t) {
    if (!accepts(t)) throw ArgumentError.value(t.id);
    final state = settings.read();
    if (!sameData(
          state.paths.keys.toList()..sort(),
          (t.desired as Map)['monitors'],
        ) ||
        state.paths.values.any((v) => v.isEmpty) ||
        !_positions.containsKey(state.fit)) {
      throw StateError('屏幕连接或桌面模式已变化，请重新预检');
    }
    return state;
  }

  Future<String> _hash(String path) async {
    if (isLinkedImportPath(path)) throw const FormatException('不能使用链接文件');
    return (await sha256.bind(File(path).openRead()).single).toString();
  }

  @override
  Future<Snap> capture(Target t) async {
    final state = _read(t);
    final paths = state.paths.values.toSet();
    return Snap(
      exists: true,
      type: 'desktop-wallpaper',
      content: {
        'paths': state.paths,
        'fit': state.fit,
        'hashes': {for (final path in paths) path: await _hash(path)},
      },
      backupOnlyFiles: paths,
    );
  }

  Future<WallpaperState> _desired(Target t) async {
    final data = t.desired as Map;
    final paths = <String, String>{};
    for (final e in (data['images'] as Map).entries) {
      final id = e.value as String;
      final path = library.resolve(id).path;
      if (!t.assets.contains(id) ||
          !{
            '.jpg',
            '.jpeg',
            '.png',
          }.contains(p.extension(path).toLowerCase()) ||
          await _hash(path) != id) {
        throw const FormatException('壁纸资源不匹配');
      }
      paths[e.key as String] = path;
    }
    return (paths: paths, fit: data['fit'] as String);
  }

  bool _matches(WallpaperState current, WallpaperState expected) =>
      current.fit == expected.fit &&
      expected.paths.entries.every((e) => current.paths[e.key] == e.value);

  // The layout is global. Compensate a failed multi-call update locally,
  // before the coordinator has a verified after-snapshot.
  void _replace(Target t, WallpaperState desired) {
    final before = _read(t);
    if (!before.paths.keys.toSet().containsAll(desired.paths.keys)) {
      throw StateError('缺少目标屏幕');
    }
    void set(WallpaperState value) {
      for (final e in value.paths.entries) {
        if (_read(t).paths[e.key] != e.value) settings.image(e.key, e.value);
      }
      if (_read(t).fit != value.fit) settings.position(value.fit);
      if (!_matches(_read(t), value)) throw StateError('壁纸复读失败');
    }

    try {
      set((paths: {...before.paths, ...desired.paths}, fit: desired.fit));
    } catch (_) {
      set(before);
      rethrow;
    }
  }

  @override
  Future<void> write(Target t) async => _replace(t, await _desired(t));
  @override
  Future<bool> verify(Target t) async => _matches(_read(t), await _desired(t));
  Future<void> _restoreFile(String path, String backup, String digest) async {
    final target = File(path);
    if (await target.exists()) return;
    final source = File(backup);
    if (isLinkedImportPath(path) ||
        isLinkedImportPath(source.path) ||
        !await source.exists() ||
        await _hash(source.path) != digest) {
      throw const FormatException('原壁纸无法恢复');
    }
    final directory = target.parent;
    await directory.create(recursive: true);
    final temporary = File(
      p.join(
        directory.path,
        '.deskora-wallpaper-${DateTime.now().microsecondsSinceEpoch}-${p.basename(path)}.tmp',
      ),
    );
    try {
      await source.openRead().pipe(temporary.openWrite());
      if (await _hash(temporary.path) != digest) {
        throw StateError('原壁纸临时副本摘要不符');
      }
      if (await target.exists()) {
        return;
      }
      await temporary.rename(target.path);
      if (await _hash(target.path) != digest) throw StateError('原壁纸发布后摘要不符');
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  @override
  Future<void> restore(Target t, Snap before) async {
    _read(t);
    final data = before.content as Map;
    final paths = Map<String, String>.from(data['paths']);
    if (before.type != 'desktop-wallpaper' ||
        !sameData(
          paths.keys.toList()..sort(),
          (t.desired as Map)['monitors'],
        )) {
      throw const FormatException('壁纸快照无效');
    }
    for (final path in paths.values.toSet()) {
      final file = File(path);
      final digest = (data['hashes'] as Map)[path];
      if (!await file.exists()) {
        final backup = before.files[path]!;
        if (isLinkedImportPath(path) || await _hash(backup) != digest) {
          throw const FormatException('原壁纸无法恢复');
        }
        await _restoreFile(path, backup, digest as String);
      }
      if (await _hash(path) != digest) throw StateError('原壁纸文件已改变');
    }
    _replace(t, (paths: paths, fit: data['fit'] as String));
  }
}

const _positions = {
  'fill': DWPOS_FILL,
  'fit': DWPOS_FIT,
  'stretch': DWPOS_STRETCH,
  'tile': DWPOS_TILE,
  'center': DWPOS_CENTER,
};

class WindowsWallpaperSettings implements WallpaperSettings {
  WindowsWallpaperSettings(this.allowed);
  final bool Function() allowed;

  T _withDesktop<T>(T Function(IDesktopWallpaper, Arena) run) {
    if (!Platform.isWindows || !allowed()) throw StateError('壁纸功能未经实机验证');
    return using((arena) {
      final key = arena<Pointer>();
      if (RegOpenKeyEx(
            HKEY_CURRENT_USER,
            arena.pcwstr(
              r'Software\Microsoft\Windows\CurrentVersion\Explorer\Wallpapers',
            ),
            null,
            KEY_QUERY_VALUE,
            key,
          ) !=
          ERROR_SUCCESS) {
        throw StateError('无法确定背景模式');
      }
      try {
        final type = arena<Uint32>(),
            mode = arena<Uint32>(),
            size = arena<Uint32>()..value = 4;
        if (RegQueryValueEx(
                  HKEY(key.value),
                  arena.pcwstr('BackgroundType'),
                  type,
                  mode.cast(),
                  size,
                ) !=
                ERROR_SUCCESS ||
            type.value != REG_DWORD ||
            size.value != 4 ||
            mode.value != 0) {
          throw StateError('仅支持静态图片，聚焦和幻灯片不可写');
        }
      } finally {
        RegCloseKey(HKEY(key.value));
      }
      final desktop = createInstance<IDesktopWallpaper>(DesktopWallpaper);
      try {
        if (desktop.getStatus() & 6 != 0) throw StateError('幻灯片或远程会话不可写');
        return run(desktop, arena);
      } finally {
        desktop.release();
      }
    });
  }

  String _take(PWSTR text) {
    if (text == nullptr) throw StateError('无法读取壁纸');
    try {
      return text.toDartString();
    } finally {
      CoTaskMemFree(text.cast());
    }
  }

  @override
  WallpaperState read() => _withDesktop((desktop, arena) {
    final paths = <String, String>{};
    final count = desktop.getMonitorDevicePathCount();
    for (var i = 0; i < count; i++) {
      final id = _take(desktop.getMonitorDevicePathAt(i));
      final monitor = arena.pcwstr(id);
      final rect = desktop.getMonitorRECT(monitor);
      try {
        if (rect.ref.right <= rect.ref.left ||
            rect.ref.bottom <= rect.ref.top) {
          throw StateError('显示器未连接');
        }
      } finally {
        free(rect);
      }
      paths[id] = _take(desktop.getWallpaper(monitor));
    }
    final position = desktop.getPosition();
    return (
      paths: paths,
      fit: _positions.entries.singleWhere((e) => e.value == position).key,
    );
  });
  @override
  void image(String identity, String path) => _withDesktop(
    (desktop, arena) =>
        desktop.setWallpaper(arena.pcwstr(identity), arena.pcwstr(path)),
  );
  @override
  void position(String fit) =>
      _withDesktop((desktop, _) => desktop.setPosition(_positions[fit]!));
}
