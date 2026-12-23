import 'dart:io';

import 'package:path/path.dart' as p;

import '../apply/module.dart';
import '../colors/module.dart';
import '../cursor/cursor_module.dart';
import '../cursor/decode.dart';
import '../icons/module.dart';
import '../ime/ime_module.dart';
import '../library/store.dart';
import '../packages/format.dart';
import '../sounds/module.dart';
import '../wallpaper/module.dart';

const _factories = <String, Module Function()>{
  'ime': ImeModule.new,
  'wallpaper': WallpaperModule.new,
  'colors': ColorModule.new,
  'cursor': CursorModule.new,
  'icons': IconModule.new,
  'sounds': SoundModule.new,
};

const _capabilities = {
  'colors': ColorModule.capability,
  'wallpaper': 'wallpaper.static',
  'icons': IconModule.capability,
  'sounds': SoundModule.capability,
};

Module readModule(String id, Map<String, Object?> config) {
  final factory = _factories[id];
  if (factory == null) throw const FormatException('此模块无法导出');
  final module = factory();
  final normalized = module.parse(config);
  if (!normalized.keys.toSet().containsAll(config.keys)) {
    throw const FormatException('模块含有不可分享的字段');
  }
  return module;
}

Bundle compose(
  String name,
  List<Module> modules, {
  Map<String, List<String>> requires = const {},
  Map<String, int> skipped = const {},
}) {
  final title = name.trim();
  if (title.isEmpty ||
      title.length > 256 ||
      RegExp(r'[\x00-\x1f\x7f\\/:*?"<>|]').hasMatch(title)) {
    throw const FormatException('请填写方案名称，勿包含路径或特殊符号');
  }
  if (modules.isEmpty && skipped.isEmpty) {
    throw const FormatException('请勾选至少一类内容');
  }
  final configs = <String, Map<String, Object?>>{};
  final assets = <String>{};
  for (final module in modules) {
    final id = module.id;
    if (configs.containsKey(id)) throw const FormatException('方案模块重复');
    // Only the module parser's canonical fields can cross the machine boundary.
    final data = readModule(id, module.export()).export();
    configs[id] = data;
    if (data['image'] case final String image) {
      if (!SoundModule.isAsset(image)) throw const FormatException('请先保存皮肤原图');
      assets.add(image);
    }
    for (final key in ['roles', 'targets', 'events', 'images']) {
      if (data[key] case final Map<String, String> values) {
        assets.addAll(values.values.where(SoundModule.isAsset));
      }
    }
  }
  return Bundle(
    kind: 'scheme',
    name: title,
    modules: configs,
    assets: assets,
    skippedModules: skipped,
    requires: {
      for (final id in configs.keys)
        id: {?_capabilities[id], ...?requires[id]}.toList(),
    },
  );
}

Map<String, Object?> _record(Bundle b) => {
  'name': b.name,
  'modules': b.modules,
  'requires': b.requires,
  'skipped': b.skippedModules,
};

Future<int> saveScheme(Library library, Bundle bundle) =>
    library.save('scheme', bundle.name, _record(bundle), bundle.assets);

Future<Bundle> openScheme(Library library, int version) async {
  final data = await library.loadVersion(version);
  return compose(
    data['name'] as String,
    [
      for (final e in (data['modules'] as Map<String, dynamic>).entries)
        readModule(e.key, e.value as Map<String, Object?>),
    ],
    requires: {
      for (final e in (data['requires'] as Map<String, dynamic>).entries)
        e.key: (e.value as List).cast<String>(),
    },
    skipped: Map<String, int>.from(data['skipped'] as Map),
  );
}

Future<Bundle> importScheme(
  File file,
  Library library, {
  void Function(int)? onSaved,
}) async {
  if (p.extension(file.path).toLowerCase() != '.zyscheme') {
    throw const FormatException('请选择 .zyscheme 方案包');
  }
  late Bundle clean;
  late int version;
  await readBundle(
    file,
    library,
    publishScheme: (raw, records) async {
      clean = compose(
        raw.name,
        [for (final e in raw.modules.entries) readModule(e.key, e.value)],
        requires: raw.requires,
        skipped: raw.skippedModules,
      );
      final sources = <File, String>{};
      for (final entry in records.entries) {
        final source = entry.key;
        if (!clean.assets.contains(entry.value)) {
          // Unsupported modules may have assets. Check them without publishing.
          await validateLibraryResource(source);
          continue;
        }
        switch (p.extension(source.path).toLowerCase()) {
          case '.cur' || '.ani':
            await decodeCursorPreview(readCursorAsset(source, entry.value));
          case '.ico':
            decodeIcon(await source.readAsBytes());
        }
        sources[source] = entry.value;
      }
      version = await library.ingestVersion(
        sources,
        'scheme',
        clean.name,
        _record(clean),
        clean.assets,
      );
    },
  );
  onSaved?.call(version);
  return clean;
}
