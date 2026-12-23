import 'package:path/path.dart' as p;

import '../cursor/roles.dart';
import '../icons/module.dart';
import '../sounds/module.dart';
import 'store.dart';

const resourceLabels = {
  'image': '图片',
  'cursor': '鼠标指针',
  'icon': '图标',
  'sound': '声音',
};

Map<String, String> _schemeLabels(Library library) {
  final result = <String, String>{};
  for (final scheme in library.recentSchemeContents()) {
    final modules = scheme['modules'];
    if (modules is! Map) continue;
    void record(Object? id, String description) {
      if (id is String && id.length == 64) {
        result.putIfAbsent(id, () => description);
      }
    }

    void group(
      String kind,
      String field,
      Map<String, String> labels,
      String fallback,
    ) {
      final module = modules[kind];
      if (module is! Map) return;
      final mapping = module[field];
      if (mapping is! Map) return;
      for (final entry in mapping.entries) {
        record(entry.value, labels[entry.key] ?? fallback);
      }
    }

    group('cursor', 'roles', cursorRoles, '鼠标指针');
    group('icons', 'targets', IconModule.targetsByName, '图标');
    group('sounds', 'events', SoundModule.events, '声音');
    final ime = modules['ime'];
    if (ime is Map) record(ime['image'], '输入法背景');
    group('wallpaper', 'images', const {}, '桌面壁纸');
  }
  return result;
}

extension ResourceCatalog on Library {
  Future<List<Map<String, Object?>>> catalog({String? kind}) async {
    final rows = await search(kind: kind);
    late final labels = _schemeLabels(this);
    for (final row in rows) {
      final id = row['id'] as String;
      final names = row['names'] as List<String>;
      final alias = names.where((n) => !n.startsWith(id)).firstOrNull;
      row['name'] =
          alias ??
          '${labels[id] ?? resourceLabels[row['kind']] ?? '资源'} · ${id.substring(0, 6).toUpperCase()}';
    }
    return rows;
  }
}

class ResourceItem {
  ResourceItem._(
    this.id,
    this.kind,
    this.title,
    this.names,
    this.size,
    this.favorite,
    this.suffix,
  );
  final String id, kind, title, suffix;
  final List<String> names;
  final int size;
  bool favorite;
  late final String keywords = [title, ...names].join('\n').toLowerCase();
  String get label => resourceLabels[kind] ?? kind;
  String get bytes => size < 1024
      ? '$size B'
      : size < 1048576
      ? '${(size / 1024).toStringAsFixed(1)} KB'
      : '${(size / 1048576).toStringAsFixed(1)} MB';

  static Future<List<ResourceItem>> read(Library library) async {
    final rows = await library.catalog();
    return [
      for (final row in rows)
        ResourceItem._(
          row['id'] as String,
          row['kind'] as String,
          row['name'] as String,
          row['names'] as List<String>,
          row['size'] as int,
          row['favorite'] == true,
          p
              .extension((row['names'] as List<String>).first)
              .replaceFirst('.', '')
              .toUpperCase(),
        ),
    ];
  }
}
