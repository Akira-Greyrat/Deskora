import '../apply/module.dart';

class IconModule implements Module {
  static const moduleId = 'icons';
  static const targetsByName = {
    'system': '此电脑',
    'network': '网络',
    'folder': '普通文件夹',
    'shortcut': '快捷方式',
  };
  static bool needsPath(String slot) => slot == 'folder' || slot == 'shortcut';
  static String targetId(String slot) => 'desktop.icon.$slot';
  static const capability = 'icons.writable';

  Map<String, Object?> _config = const {};
  @override
  String get id => moduleId;
  @override
  Map<String, Object?> export() => _config;
  @override
  Support detect(Host host) =>
      host.capabilities.contains(capability) ? Support.exact : Support.preview;

  @override
  Map<String, Object?> parse(Map<String, Object?> data) {
    final raw = data['targets'];
    if (data.length != 1 || raw is! Map || raw.isEmpty) {
      throw const FormatException('请选择图标目标，方案不可包含本机绑定');
    }
    final result = <String, String>{};
    for (final entry in raw.entries) {
      final key = entry.key, value = entry.value;
      if (key is! String ||
          !targetsByName.containsKey(key) ||
          value is! String ||
          !RegExp(r'^[a-f0-9]{64}$').hasMatch(value)) {
        throw const FormatException('图标目标或资源无效');
      }
      result[key] = value;
    }
    return _config = Map.unmodifiable({
      'targets': Map<String, String>.unmodifiable(result),
    });
  }

  @override
  List<Target> targets(Host host, Map<String, Object?> data) {
    final slots = data['targets'] as Map<String, String>;
    return slots.entries.map((entry) {
      final slot = entry.key;
      final key = targetId(slot);
      final binding = needsPath(slot) ? key : null;
      final path = binding == null ? null : host.bindings[binding];
      return Target(
        key,
        {'slot': slot, 'ico': entry.value, 'path': ?path},
        binding: binding,
        assets: {entry.value},
        field: targetsByName[slot],
        manualReason: binding != null && (path == null || path.trim().isEmpty)
            ? ManualReason.unbound
            : null,
      );
    }).toList();
  }
}
