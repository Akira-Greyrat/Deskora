import 'dart:io';

import 'package:crypto/crypto.dart';

import '../library/store.dart';
import '../apply/module.dart';

Future<File> resolveWave(Library library, String id) async {
  final file = library.resolve(id);
  if (!file.path.toLowerCase().endsWith('.wav')) {
    throw const FormatException('请选择 WAV 文件');
  }
  await validateLibraryResource(file);
  if ((await sha256.bind(file.openRead()).first).toString() != id) {
    throw const FormatException('音频内容已变化');
  }
  return file;
}

class SoundModule implements Module {
  static const capability = 'sounds.writable';
  static const events = {
    'SystemNotification': '系统通知',
    'SystemAsterisk': '信息提示',
    'SystemExclamation': '警告',
    'SystemHand': '严重错误',
    'SystemQuestion': '询问',
    'DeviceConnect': '设备连接',
    'DeviceDisconnect': '设备断开',
    'SystemExit': '退出 Windows',
  };
  static bool isAsset(String value) =>
      RegExp(r'^[0-9a-f]{64}$').hasMatch(value);
  @override
  String get id => 'sounds';
  @override
  Support detect(Host host) =>
      host.capabilities.contains(capability) ? Support.exact : Support.preview;
  Map<String, String> _events = {};
  @override
  Map<String, Object?> parse(Map<String, Object?> data) {
    final raw = data['events'];
    if (data.length != 1 || raw is! Map<String, Object?> || raw.isEmpty) {
      throw const FormatException('请选择声音事件');
    }
    final result = <String, String>{};
    for (final MapEntry(:key, :value) in raw.entries) {
      if (!events.containsKey(key) ||
          value is! String ||
          (value != 'silent' && value != 'default' && !isAsset(value))) {
        throw const FormatException('无效的声音事件或资源');
      }
      result[key] = value;
    }
    _events = Map.unmodifiable(result);
    return export();
  }

  @override
  Map<String, Object?> export() => {'events': _events};
  @override
  List<Target> targets(Host host, Map<String, Object?> data) => [
    for (final MapEntry(:key, :value)
        in (data['events'] as Map<String, String>).entries)
      Target(
        'sounds.$key',
        value,
        field: events[key],
        assets: {if (isAsset(value)) value},
      ),
  ];
}
