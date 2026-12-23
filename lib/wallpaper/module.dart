import '../apply/module.dart';

String? targetFor(String slot, Host host) {
  final identity = host.bindings[slot];
  return identity != null &&
          identity.isNotEmpty &&
          host.capabilities.contains('monitor:$identity')
      ? identity
      : null;
}

class WallpaperModule implements Module {
  static const moduleId = 'wallpaper';
  static const targetId = 'desktop.wallpaper';
  @override
  String get id => moduleId;
  Map<String, Object?> _config = const {};
  @override
  Map<String, Object?> export() => _config;
  @override
  Support detect(Host host) =>
      host.capabilities.contains('wallpaper.static') &&
          !host.capabilities.any(
            {
              'wallpaper.spotlight',
              'wallpaper.slideshow',
              'wallpaper.unrecoverable',
            }.contains,
          )
      ? Support.exact
      : Support.preview;
  @override
  Map<String, Object?> parse(Map<String, Object?> data) {
    final raw = data['images'];
    final fit = switch (data['fit']) {
      'cover' => 'fill',
      'contain' => 'fit',
      final v => v,
    };
    if (data.length != 2 ||
        raw is! Map ||
        raw.isEmpty ||
        !{'fill', 'fit', 'stretch'}.contains(fit)) {
      throw const FormatException('请选择静态壁纸及适配方式');
    }
    final images = <String, String>{};
    for (final e in raw.entries) {
      final slot = e.key, image = e.value;
      if (slot is! String ||
          !RegExp(r'^screen[1-9][0-9]?$').hasMatch(slot) ||
          image is! String ||
          !RegExp(r'^[0-9a-f]{64}$').hasMatch(image)) {
        throw const FormatException('壁纸槽位或图片无效');
      }
      images[slot] = image;
    }
    return _config = Map.unmodifiable({
      'images': Map<String, String>.unmodifiable(images),
      'fit': fit,
    });
  }

  @override
  List<Target> targets(Host host, Map<String, Object?> data) {
    final images = data['images'] as Map<String, String>;
    final bound = <String, String>{};
    final monitors = [
      for (final cap in host.capabilities)
        if (cap.startsWith('monitor:')) cap.substring(8),
    ]..sort();
    for (final e in images.entries) {
      final monitor = targetFor(e.key, host);
      if (monitor == null || bound.containsKey(monitor)) {
        return [
          Target(
            targetId,
            null,
            manualReason: ManualReason.unbound,
            field: e.key,
          ),
        ];
      }
      bound[monitor] = e.value;
    }
    return [
      Target(
        targetId,
        {'images': bound, 'fit': data['fit'], 'monitors': monitors},
        assets: images.values.toSet(),
        field: '分屏壁纸与全局适配',
      ),
    ];
  }
}
