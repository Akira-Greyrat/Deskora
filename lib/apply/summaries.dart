import '../icons/module.dart';
import '../sounds/module.dart';
import 'module.dart';

String _fit(Object? fit) => switch (fit) {
  'fill' || 'cover' => '填充',
  'fit' || 'contain' => '适应',
  _ => '拉伸',
};

String _sound(Object? value) => switch (value) {
  'silent' => '静音',
  'default' => '默认',
  _ => '自定义音频',
};

String moduleSummary(String id, Map<String, Object?>? data) {
  if (data == null) return '此版本暂不支持，将跳过';
  final sounds = data['events'] as Map?;
  final icons = data['targets'] as Map?;
  final roles = data['roles'] as Map?;
  final images = data['images'] as Map?;
  return switch (id) {
    'colors' => [
      if (data['systemDark'] case final bool dark) dark ? '系统深色' : '系统浅色',
      if (data['appsDark'] case final bool dark) dark ? '应用深色' : '应用浅色',
      if (data['accent'] case final String value) '强调色 $value',
      if (data['transparency'] case final bool value) value ? '透明开启' : '透明关闭',
    ].join(' · '),
    'sounds' => [
      for (final e in sounds!.entries.take(2))
        '${SoundModule.events[e.key]} · ${_sound(e.value)}',
      if (sounds.length > 2) '等 ${sounds.length} 项',
    ].join('，'),
    'icons' => icons!.keys.map((k) => IconModule.targetsByName[k]).join('、'),
    'cursor' => '${roles!.length} 个指针角色 · 保留未指定的角色',
    'wallpaper' => '${images!.length} 块屏幕 · ${_fit(data['fit'])}',
    'ime' =>
      '${data['image'] == null ? "纯色" : "图片"}背景 · 字号 ${data['font'] ?? 18} · 高亮 ${data['highlight'] ?? "#2B558A"}',
    _ => '暂不支持此模块',
  };
}

String targetName(String id) {
  if (id.startsWith('desktop.icon.')) {
    return IconModule.targetsByName[id.split('.').last] ?? '图标';
  }
  if (id.startsWith('sounds.')) {
    return SoundModule.events[id.split('.').last] ?? '声音';
  }
  return switch (id) {
    'colors.personalize' => '系统配色',
    'desktop.wallpaper' => '桌面壁纸',
    'windows.cursor.scheme' => '指针方案',
    _ => '系统设置',
  };
}

String targetSummary(Target t) {
  final data = t.desired;
  final title = targetName(t.id);
  if (t.id.startsWith('sounds.')) return '$title · ${_sound(data)}';
  if (t.id.startsWith('desktop.icon.') && data is Map) {
    return '$title · ${data["path"] ?? "替换图标"}';
  }
  if (t.id == 'windows.cursor.scheme' && data is Map) {
    final roles = data['roles'];
    if (roles is Map) {
      return '$title · ${roles.length} 个角色 · ${data['size']} px';
    }
    return '$title · ${data.length} 个角色';
  }
  return title;
}
