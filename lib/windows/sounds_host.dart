import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart' show using;
import 'package:win32/win32.dart';

import '../apply/module.dart';
import '../library/store.dart';
import '../sounds/module.dart';

typedef SoundValue = (int, String);

abstract interface class SoundSettings {
  SoundValue get scheme;
  SoundValue? read(String event, {bool standard = false});
  void replace(String event, SoundValue? value);
}

class SoundsHost implements PlatformAdapter {
  SoundsHost(this.library, this.settings);
  final Library library;
  final SoundSettings settings;
  bool accepts(Target t) =>
      t.id.startsWith('sounds.') &&
      SoundModule.events.containsKey(t.id.substring(7));
  String _event(Target t) {
    if (!accepts(t)) throw ArgumentError('未知声音事件');
    return t.id.substring(7);
  }

  Future<SoundValue> _desired(Target t) async {
    final event = _event(t);
    final value = t.desired as String;
    if (value == 'silent') return (REG_SZ, '');
    if (value == 'default') {
      return settings.read(event, standard: true) ??
          (throw StateError('没有默认映射'));
    }
    if (!t.assets.contains(value)) throw StateError('未声明声音文件');
    return (REG_SZ, (await resolveWave(library, value)).path);
  }

  // Coordinator checks this target's final capture against its durable backup
  // immediately before write. Keep that exact snapshot per plan target.
  final _captured = Expando<Snap>();
  @override
  Future<Snap> capture(Target target) async {
    final snap = _snapshot(target);
    _captured[target] = snap;
    return snap;
  }

  Snap _snapshot(Target target) {
    final event = _event(target);
    final scheme = settings.scheme;
    final current = settings.read(event);
    return Snap(
      exists: current != null,
      type: current?.$1.toString(),
      content: <String, Object?>{
        'scheme': scheme.$2,
        'schemeType': scheme.$1,
        'path': current?.$2,
      },
    );
  }

  @override
  Future<void> write(Target t) async {
    final before = _captured[t];
    if (before == null) throw StateError('尚未备份声音事件');
    _captured[t] = null;
    final desired = await _desired(t);
    // No asynchronous gap between the final comparison and replacement.
    if (!sameData(_snapshot(t).toJson(), before.toJson())) {
      throw StateError('声音方案或事件已改变');
    }
    settings.replace(_event(t), desired);
  }

  @override
  Future<bool> verify(Target t) async =>
      await _desired(t) == settings.read(_event(t));
  @override
  Future<void> restore(Target t, Snap before) async {
    final data = before.content as Map;
    if (settings.scheme != (data['schemeType'], data['scheme'])) {
      throw StateError('声音方案已改变');
    }
    settings.replace(
      _event(t),
      before.exists ? (int.parse(before.type!), data['path'] as String) : null,
    );
  }
}

class WindowsSoundSettings implements SoundSettings {
  WindowsSoundSettings(this.allowed);
  final bool Function() allowed;
  static const root = r'AppEvents\Schemes';
  String _path(String event, bool standard) {
    if (!SoundModule.events.containsKey(event)) throw ArgumentError('未知事件');
    return '$root\\Apps\\.Default\\$event\\${standard ? '.Default' : '.Current'}';
  }

  void _check(int code) {
    if (code != ERROR_SUCCESS) throw OSError('无法访问声音设置', code);
  }

  // Never create registry keys. Missing values in existing keys can be restored.
  T _access<T>(String path, bool write, T Function(HKEY) use) {
    if (!Platform.isWindows || !allowed()) throw StateError('声音设置未经验证');
    return using((arena) {
      final out = arena<Pointer>();
      _check(
        RegOpenKeyEx(
          HKEY_CURRENT_USER,
          arena.pcwstr(path),
          null,
          write ? KEY_SET_VALUE : KEY_QUERY_VALUE,
          out,
        ),
      );
      final key = HKEY(out.value);
      try {
        return use(key);
      } finally {
        RegCloseKey(key);
      }
    });
  }

  SoundValue? _read(String path) => _access(
    path,
    false,
    (key) => using((arena) {
      final type = arena<Uint32>(), size = arena<Uint32>()..value = 65536;
      final data = arena<Uint16>(32768);
      final code = RegQueryValueEx(
        key,
        arena.pcwstr(''),
        type,
        data.cast(),
        size,
      );
      if (code == ERROR_FILE_NOT_FOUND) return null;
      _check(code);
      if ((type.value != REG_SZ && type.value != REG_EXPAND_SZ) ||
          size.value < 2 ||
          size.value.isOdd ||
          data[size.value ~/ 2 - 1] != 0) {
        throw StateError('不支持的声音值类型');
      }
      final value = String.fromCharCodes(data.asTypedList(size.value ~/ 2 - 1));
      if (value.contains('\x00')) throw StateError('无效声音路径');
      return (type.value, value);
    }),
  );
  @override
  SoundValue get scheme => _read(root) ?? (throw StateError('缺少声音方案'));
  @override
  SoundValue? read(String event, {bool standard = false}) =>
      _read(_path(event, standard));
  @override
  void replace(String event, SoundValue? value) => _access(
    _path(event, false),
    true,
    (key) => using((arena) {
      final name = arena.pcwstr('');
      if (value == null) {
        final code = RegDeleteValue(key, name);
        if (code != ERROR_FILE_NOT_FOUND) _check(code);
      } else {
        final (type, path) = value;
        if (type != REG_SZ && type != REG_EXPAND_SZ) {
          throw StateError('无效声音值类型');
        }
        _check(
          RegSetValueEx(
            key,
            name,
            REG_VALUE_TYPE(type),
            arena.pcwstr(path).cast(),
            (path.length + 1) * 2,
          ),
        );
      }
    }),
  );
}

class WavePreview {
  static final _play = DynamicLibrary.open('winmm.dll')
      .lookupFunction<
        Int32 Function(Pointer<Uint16>, Pointer, Uint32),
        int Function(Pointer<Uint16>, Pointer, int)
      >('PlaySoundW');
  bool _started = false;
  int _generation = 0;
  Future<void> play(Library library, String id) async {
    stop();
    final token = _generation;
    final file = await resolveWave(library, id);
    if (token != _generation) return;
    // SND_FILENAME | SND_NODEFAULT | SND_ASYNC
    _started = using(
      (arena) => _play(arena.pcwstr(file.path).cast(), nullptr, 0x20003) != 0,
    );
    if (!_started) throw StateError('无法试听');
  }

  void stop() {
    _generation++;
    if (_started) {
      _play(nullptr, nullptr, 0);
      _started = false;
    }
  }
}
