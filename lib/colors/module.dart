import '../apply/module.dart';

class ColorModule implements Module {
  static const capability = 'colors.writable';
  static const keys = {'systemDark', 'appsDark', 'accent', 'transparency'};
  @override
  String get id => 'colors';
  Map<String, Object?> _data = {};

  @override
  Support detect(Host host) =>
      host.capabilities.contains(capability) &&
          !host.capabilities.contains('colors.contrast') &&
          !host.capabilities.contains('colors.policy')
      ? Support.exact
      : Support.preview;

  @override
  Map<String, Object?> parse(Map<String, Object?> data) {
    if (data.isEmpty) throw const FormatException('请选择至少一项配色');
    for (final MapEntry(:key, :value) in data.entries) {
      if (!keys.contains(key) ||
          (key == 'accent'
              ? value is! String ||
                    !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)
              : value is! bool)) {
        throw const FormatException('配色格式无效');
      }
    }
    return _data = Map.unmodifiable(data);
  }

  // Selected values share one theme backup and one settings notification.
  @override
  List<Target> targets(Host host, Map<String, Object?> data) => [
    Target('colors.personalize', data, field: data.keys.join(', ')),
  ];
  @override
  Map<String, Object?> export() => _data;
}
