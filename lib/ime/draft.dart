import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../library/store.dart';
import '../packages/bundle.dart';

const templates = {
  '晴屿听潮': ('assets/coast.jpg', '#2B558A'),
  '远山青黛': ('assets/mountain.png', '#34675E'),
  '樱落春风': ('assets/sakura.png', '#A04564'),
  '星河入梦': ('assets/night.png', '#454780'),
  '竹影清风': ('assets/bamboo.png', '#42622D'),
  '落日余晖': ('assets/sunset.png', '#A64D32'),
};

class ImeDraft {
  ImeDraft._(
    this.image,
    this.fit,
    this.light,
    this.shade,
    this.size,
    this.font,
    this.color,
    this.highlight,
  );
  final String? image;
  final String fit, color, highlight;
  final int size;
  final num light, shade, font;

  factory ImeDraft.template(String name) {
    final (path, highlight) = templates[name]!;
    return ImeDraft.fromMap({
      'image': path,
      'highlight': highlight,
      if (path.endsWith('night.png')) 'shade': 68,
    });
  }

  factory ImeDraft.fromMap(Map<String, Object?> data) {
    num range(String key, num initial, int min, int max) {
      final value = data[key] ?? initial;
      if (value is num && value >= min && value <= max) return value;
      throw FormatException('皮肤参数 $key 超出范围');
    }

    String hex(String key, String initial) {
      final value = data[key] ?? initial;
      if (value is String && RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)) {
        return value;
      }
      throw FormatException('颜色 $key 需要 #RRGGBB');
    }

    final fit = data['fit'] ?? 'cover';
    final size = range('size', 1, 0, 2);
    final image = data['image'];
    if (image != null &&
        (image is! String ||
            (!templates.values.any((e) => e.$1 == image) &&
                !RegExp(r'^[a-f0-9]{64}$').hasMatch(image)))) {
      throw const FormatException('图片引用无效');
    }
    if (!{'cover', 'contain', '100% 100%', 'stretch'}.contains(fit) ||
        size != size.round()) {
      throw const FormatException('图片适配或高度无效');
    }
    return ImeDraft._(
      image as String?,
      fit == 'stretch' ? '100% 100%' : fit as String,
      range('light', 65, 0, 100),
      range('shade', 26, 0, 90),
      size.round(),
      range('font', 18, 14, 26),
      hex('color', '#121F39'),
      hex('highlight', '#2B558A'),
    );
  }
  Map<String, Object?> toMap() => {
    'image': ?image,
    'fit': fit,
    'light': light,
    'shade': shade,
    'size': size,
    'font': font,
    'color': color,
    'highlight': highlight,
  };
  bool get builtin => image?.startsWith('assets/') ?? false;
  Future<ImeDraft> materialize(Library library) async {
    if (!builtin) return this;
    final bytes = await rootBundle.load(image!);
    final dir = await Directory.systemTemp.createTemp('deskora-image-');
    try {
      final file = File(p.join(dir.path, p.basename(image!)));
      await file.writeAsBytes(Uint8List.sublistView(bytes));
      return ImeDraft.fromMap({
        ...toMap(),
        'image': await library.ingest(file),
      });
    } finally {
      await dir.delete(recursive: true);
    }
  }

  Set<String> get refs => {?image};
  Future<int> save(Library library, String name) async {
    final draft = await materialize(library);
    return library.save('ime', name, draft.toMap(), draft.refs);
  }

  Bundle bundle(String name) =>
      Bundle(kind: 'ime', name: name, modules: {'ime': toMap()}, assets: refs);
}
