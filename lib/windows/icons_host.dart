import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../apply/module.dart';
import '../cursor/decode.dart';
import '../icons/desktop_ini.dart';
import '../icons/module.dart';
import '../library/store.dart';

export 'windows_icon_settings.dart' show WindowsIconSettings;

abstract interface class IconSettings {
  Map<String, Object?> readSystem(String slot);
  void writeSystem(String slot, Map<String, Object?> value);
  int attributes(String path, {required bool directory});
  void setAttributes(String path, int flags);
  Map<String, Object?> shortcut(String path, {String? icon});
  void refresh(String? path);
}

typedef _State = Map<String, Object?>;

class IconsHost implements PlatformAdapter {
  IconsHost(this.library, this.settings);
  final Library library;
  final IconSettings settings;
  // Coordinator captures the same target immediately before writing it.
  // Keep that expectation separate from other plans for the same folder.
  final _folderSnapshots = Expando<_State>();

  bool accepts(Target t) => IconModule.targetsByName.keys.any(
    (slot) => IconModule.targetId(slot) == t.id,
  );

  ({String slot, String? path}) _destination(Target t) {
    final data = t.desired as Map;
    final slot = data['slot'] as String;
    final path = data['path'] as String?;
    if (!accepts(t) ||
        t.id != IconModule.targetId(slot) ||
        IconModule.needsPath(slot) != (path != null)) {
      throw const FormatException('图标目标不匹配');
    }
    if (path != null &&
        (t.binding != t.id ||
            !p.isAbsolute(path) ||
            isLinkedImportPath(path) ||
            p.rootPrefix(path) == path ||
            p.normalize(path) != path ||
            (slot == 'shortcut' &&
                p.extension(path).toLowerCase() != '.lnk'))) {
      throw const FormatException('仅支持本地普通文件夹和 .lnk 文件');
    }
    return (slot: slot, path: path);
  }

  String _desired(Target t) {
    final id = (t.desired as Map)['ico'] as String;
    final file = library.resolve(id);
    if (!t.assets.contains(id) ||
        p.extension(file.path).toLowerCase() != '.ico') {
      throw const FormatException('图标资源类型不匹配');
    }
    final bytes = file.readAsBytesSync();
    if (sha256.convert(bytes).toString() != id) {
      throw const FormatException('图标资源已改变');
    }
    decodeIcon(bytes);
    return file.path;
  }

  // Mutable files are part of the journal snapshot, not references to
  // immutable external assets. Keep exact bytes, including encoding and BOM.
  String _backup(File file) {
    if (file.lengthSync() > 1024 * 1024) {
      throw const FormatException('配置过大，无法完整备份');
    }
    return base64Encode(file.readAsBytesSync());
  }

  File _ini(String path) {
    final file = File(p.join(path, 'desktop.ini'));
    if (isLinkedImportPath(file.path) || Directory(file.path).existsSync()) {
      throw const FormatException('desktop.ini 不是普通文件');
    }
    return file;
  }

  _State _read(Target t) {
    final (:slot, :path) = _destination(t);
    if (path == null) return settings.readSystem(slot);
    final folder = slot == 'folder';
    final flags = settings.attributes(path, directory: folder);
    if (!folder) {
      return {
        'attributes': flags,
        'bytes': _backup(File(path)),
        'link': settings.shortcut(path),
      };
    }
    final ini = _ini(path);
    if (!ini.existsSync()) return {'attributes': flags};
    final fileAttributes = settings.attributes(ini.path, directory: false);
    final bytes = _backup(ini);
    folderIconBytes(base64Decode(bytes), 'preview.ico');
    return {
      'attributes': flags,
      'iniAttributes': fileAttributes,
      'bytes': bytes,
    };
  }

  @override
  Future<Snap> capture(Target t) async {
    final state = _read(t);
    if (t.id == IconModule.targetId('folder')) _folderSnapshots[t] = state;
    return Snap(type: t.id, exists: state.containsKey('bytes'), content: state);
  }

  _State _system(String icon) => {
    'type': 1,
    'bytes': base64Encode(wideBytes('$icon,0\x00')),
  };
  _State _folder(_State old, String icon) => {
    'attributes': (old['attributes'] as int) | 1,
    'iniAttributes': ((old['iniAttributes'] as int? ?? 32) & ~128) | 6,
    'bytes': base64Encode(
      folderIconBytes(base64Decode(old['bytes'] as String? ?? ''), icon),
    ),
  };

  void _file(
    File file,
    Uint8List? content,
    int? flags, {
    _State? expected,
    void Function()? onChanged,
  }) {
    if (isLinkedImportPath(file.path)) throw const FormatException('拒绝写入链接');
    // Never infer ownership from a second existsSync check. If the snapshot
    // recorded absence, only successful exclusive creation permits rollback.
    if (expected != null && !expected.containsKey('bytes')) {
      file.createSync(exclusive: true);
      onChanged!();
    } else if (file.existsSync()) {
      final current = settings.attributes(file.path, directory: false);
      if (expected != null &&
          (expected['iniAttributes'] != current ||
              expected['bytes'] != _backup(file))) {
        throw FileSystemException('文件夹配置已变化', file.path);
      }
      // CREATE_ALWAYS cannot open a hidden/system file with normal attributes.
      settings.setAttributes(file.path, 128);
      onChanged?.call();
      if (content == null) {
        file.deleteSync();
        return;
      }
    } else if (expected != null) {
      throw FileSystemException('文件夹配置已移除', file.path);
    } else if (content == null) {
      return;
    } else {
      file.createSync(exclusive: true);
    }
    file.writeAsBytesSync(content!, flush: true);
    settings.setAttributes(file.path, flags!);
  }

  void _replace(
    Target t,
    _State data, {
    _State? expectedFolder,
    void Function()? onChanged,
  }) {
    final (:slot, :path) = _destination(t);
    if (path == null) {
      settings.writeSystem(slot, data);
    } else {
      final flags = data['attributes'] as int;
      final current = settings.attributes(path, directory: slot == 'folder');
      if (slot == 'folder') {
        if (expectedFolder != null && current != expectedFolder['attributes']) {
          throw FileSystemException('文件夹属性已变化', path);
        }
        final raw = data['bytes'] as String?;
        _file(
          _ini(path),
          raw == null ? null : base64Decode(raw),
          data['iniAttributes'] as int?,
          expected: expectedFolder,
          onChanged: onChanged,
        );
        settings.setAttributes(path, flags);
      } else {
        _file(File(path), base64Decode(data['bytes'] as String), flags);
      }
    }
    settings.refresh(path);
    if (!sameData(data, _read(t))) throw StateError('图标回读不一致');
  }

  @override
  Future<void> write(Target t) async {
    final icon = _desired(t);
    final (:slot, :path) = _destination(t);
    final before = _folderSnapshots[t] ?? _read(t);
    _folderSnapshots[t] = null;
    var rollback = slot != 'folder';
    try {
      if (slot == 'shortcut') {
        settings.shortcut(path!, icon: icon);
        settings.setAttributes(path, before['attributes'] as int);
        settings.refresh(path);
        final expected = {
          ...Map<String, Object?>.from(before['link'] as Map),
          'icon': icon,
          'index': 0,
        };
        if (!sameData(_read(t)['link'], expected)) {
          throw StateError('快捷方式目标、参数或工作目录变化');
        }
      } else if (slot == 'folder') {
        _replace(
          t,
          _folder(before, icon),
          expectedFolder: before,
          onChanged: () => rollback = true,
        );
      } else {
        _replace(t, _system(icon));
      }
    } catch (_) {
      // Before a verified after-snapshot exists the coordinator cannot infer
      // what a partially completed native operation changed.
      if (rollback) _replace(t, before);
      rethrow;
    }
  }

  @override
  Future<bool> verify(Target t) async {
    final state = _read(t);
    final icon = _desired(t);
    if (state['link'] case final Map link) {
      return link['icon'] == icon && link['index'] == 0;
    }
    return sameData(
      state,
      state.containsKey('attributes') ? _folder(state, icon) : _system(icon),
    );
  }

  @override
  Future<void> restore(Target t, Snap before) async {
    if (before.type != t.id) throw const FormatException('图标快照类型不符');
    _replace(t, before.content as _State);
  }
}
