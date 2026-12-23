import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../apply/module.dart';
import '../library/store.dart';
import 'decode.dart';
import 'roles.dart';

const cursorSizes = [32, 48, 64, 80, 96, 112, 128];
int checkedCursorSize(Object? size) {
  if (size is! int || !cursorSizes.contains(size)) {
    throw const FormatException('指针尺寸无效');
  }
  return size;
}

final _assetId = RegExp(r'^[0-9a-f]{64}$');

Map<String, String> parseCursorRoles(Object? raw) {
  if (raw is! Map || raw.isEmpty) {
    throw const FormatException('指针方案缺少角色映射');
  }
  final roles = <String, String>{};
  for (final entry in raw.entries) {
    final key = entry.key;
    final id = entry.value;
    if (key is! String ||
        !cursorRoles.containsKey(key) ||
        id is! String ||
        !_assetId.hasMatch(id)) {
      throw const FormatException('指针角色或资源标识无效');
    }
    roles[key] = id;
  }
  return roles;
}

Uint8List readCursorAsset(File file, String id) {
  final extension = cursorExtension(p.basename(file.path));
  if (extension == null) throw const FormatException('资源不是指针');
  final reader = file.openSync();
  try {
    final length = reader.lengthSync();
    if (length < 6 || length > maxResourceBytes) {
      throw const FormatException('指针文件大小无效');
    }
    final bytes = reader.readSync(length);
    final ani = String.fromCharCodes(bytes.take(4)) == 'RIFF';
    if ((extension == '.ani') != ani ||
        bytes.length != length ||
        reader.lengthSync() != length ||
        sha256.convert(bytes).toString() != id) {
      throw const FormatException('指针资源格式或摘要不符');
    }
    return bytes;
  } finally {
    reader.closeSync();
  }
}

class CursorModule implements Module {
  static const targetId = 'windows.cursor.scheme';
  static const moduleId = 'cursor';
  Map<String, Object?> _config = const {};

  @override
  String get id => moduleId;

  @override
  Support detect(Host host) => Support.exact;

  @override
  Map<String, Object?> parse(Map<String, Object?> data) {
    final cover = data['image'];
    if (cover != null && (cover is! String || !_assetId.hasMatch(cover))) {
      throw const FormatException('封面标识无效');
    }
    return _config = Map.unmodifiable({
      'image': ?cover,
      if (data.containsKey('size')) 'size': checkedCursorSize(data['size']),
      'roles': Map<String, String>.unmodifiable(
        parseCursorRoles(data['roles']),
      ),
    });
  }

  @override
  Map<String, Object?> export() => _config;

  @override
  List<Target> targets(Host host, Map<String, Object?> data) {
    final roles = parseCursorRoles(data['roles']);
    final checked = <String, ManualReason?>{};
    final result = <Target>[];
    final valid = <String, String>{};
    for (final role in cursorRoles.keys.where(roles.containsKey)) {
      final id = roles[role]!;
      final reason = checked.putIfAbsent(id, () {
        try {
          decodeCursor(readCursorAsset(host.resolveAsset(id), id));
          return null;
        } on FormatException {
          return ManualReason.invalidConfig;
        } on FileSystemException {
          return ManualReason.missingAsset;
        } on ArgumentError {
          return ManualReason.missingAsset;
        }
      });
      if (reason == null) {
        valid[role] = id;
      } else {
        result.add(
          Target(
            '$targetId.$role',
            id,
            manualReason: reason,
            field: cursorRoles[role],
          ),
        );
      }
    }
    if (valid.isNotEmpty) {
      result.add(
        Target(
          targetId,
          data.containsKey('size')
              ? {'roles': valid, 'size': checkedCursorSize(data['size'])}
              : valid,
          assets: valid.values.toSet(),
        ),
      );
    }
    return result;
  }
}
