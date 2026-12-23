import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' show ArchiveFile;
import 'package:archive/archive_io.dart' show ZipFileEncoder;
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../ime/draft.dart';
import '../library/store.dart';
import 'archive_io.dart';
import 'bundle.dart';

export 'bundle.dart';

const _imeFields = {
  'image',
  'fit',
  'light',
  'shade',
  'size',
  'font',
  'color',
  'highlight',
};
const _image = {'png', 'jpg', 'jpeg'};
const _fields = {
  'ime': _imeFields,
  'cursor': {'roles', 'image', 'size'},
  'wallpaper': {'images', 'fit'},
  'icons': {'targets'},
  'colors': {'systemDark', 'appsDark', 'accent', 'transparency'},
  'sounds': {'events'},
};
const _zipExtensions = {'json', ..._image, 'cur', 'ani', 'ico', 'wav'};
final _id = RegExp(r'^[0-9a-f]{64}$');
final _token = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]{0,95}$');
final _color = RegExp(r'^#[0-9A-Fa-f]{6}(?:[0-9A-Fa-f]{2})?$');
final _control = RegExp(r'[\x00-\x1f\x7f]');
const _maxJsonBytes = 1024 * 1024;

Never _invalid(String message) => throw FormatException(message);

Future<Bundle> readBundle(
  File file,
  Library lib, {
  // Library imports persist a skin version. The editor only opens a draft.
  bool saveSkin = false,
  // Scheme imports can validate module semantics and commit a version with
  // the resources while the verified ZIP entries are still available.
  Future<void> Function(Bundle, Map<File, String>)? publishScheme,
}) async {
  try {
    return await withExtractedZip(file, (files) async {
      final manifest = await _readObject(files['manifest.json']);
      if (manifest['version'] == '0.1-prototype') {
        _checkExtension(file, 'ime', legacy: true);
        return _readLegacy(manifest, files, lib, saveSkin);
      }
      if (manifest['version'] != 1 || manifest['version'] is! int) {
        _invalid('方案包版本不受支持');
      }
      final kind = _string(manifest['kind']);
      _checkExtension(file, kind);
      final records = <File, String>{};
      final kinds = <String, String>{};
      final paths = <String>{'manifest.json'};
      for (final item in _list(manifest['files'])) {
        final record = _object(item);
        final path = _string(record['path']);
        final length = record['length'];
        final digest = _string(record['sha256']);
        final asset = files[path];
        if (!paths.add(path) ||
            asset == null ||
            !_id.hasMatch(digest) ||
            length is! int ||
            length <= 0 ||
            length != await asset.length() ||
            await _hash(asset) != digest) {
          _invalid('方案包文件长度或校验值不匹配');
        }
        final resourceKind = resourceKinds[_extension(path)];
        if (path.startsWith('assets/') && resourceKind != null) {
          records[asset] = digest;
          kinds[digest] = resourceKind;
        } else if ((path.startsWith('preview/') ||
                path.startsWith('preview.')) &&
            resourceKind == 'image') {
          await validateLibraryResource(asset);
        } else {
          _invalid('方案包含未支持的文件');
        }
      }
      if (files.length != paths.length) _invalid('方案包含未列入清单的文件');

      final modules = <String, Map<String, Object?>>{};
      final requires = <String, List<String>>{};
      final skipped = <String, int>{};
      for (final item in _list(manifest['modules'])) {
        final module = _object(item);
        final id = _symbol(module['id']);
        final version = module['version'];
        final config = _object(module['config']);
        if (version is! int || version < 1 || requires.containsKey(id)) {
          _invalid('方案包模块版本无效或模块重复');
        }
        requires[id] = _list(module['requires']).map(_symbol).toList();
        if (version != 1 || !_fields.containsKey(id)) {
          skipped[id] = version;
        } else {
          modules[id] = _checkConfig(id, config, kinds);
        }
      }
      _checkModules(kind, requires.keys.toSet());
      final bundle = Bundle(
        kind: kind,
        name: _name(manifest['name']),
        modules: modules,
        assets: kinds.keys.toSet(),
        requires: requires,
        skippedModules: skipped,
      );
      if (kind == 'ime') {
        await _publishSkin(bundle, records, lib, saveSkin);
      } else if (publishScheme != null) {
        await publishScheme(bundle, records);
      } else if (!saveSkin && records.isNotEmpty) {
        await lib.ingestAll(records);
      }
      return bundle;
    }, extensions: _zipExtensions);
  } on LibraryImportException {
    _invalid('方案包资源损坏或格式不受支持');
  }
}

Future<void> _publishSkin(
  Bundle bundle,
  Map<File, String> records,
  Library lib,
  bool saveSkin,
) async {
  final data = bundle.modules['ime'];
  if (data == null) return; // Unsupported module, report its version only.
  final draft = ImeDraft.fromMap(data);
  if (saveSkin) {
    await lib.ingestVersion(
      records,
      'ime',
      bundle.name,
      draft.toMap(),
      draft.refs,
    );
  } else if (records.isNotEmpty) {
    await lib.ingestAll(records);
  }
}

Future<Bundle> _readLegacy(
  Map<String, Object?> manifest,
  Map<String, File> files,
  Library lib,
  bool saveSkin,
) async {
  final name = _name(manifest['name']);
  final theme = await _readObject(files['theme.json']);
  final config = <String, Object?>{
    for (final key in _imeFields)
      if (theme.containsKey(key)) key: theme[key],
  };
  final kinds = <String, String>{};
  final records = <File, String>{};
  final paths = {'manifest.json', 'theme.json'};
  if (config['image'] != null) {
    final path = _string(config['image']);
    final image = files[path];
    if (image == null ||
        p.posix.dirname(path) != 'assets' ||
        p.posix.basenameWithoutExtension(path) != 'background' ||
        !_image.contains(_extension(path))) {
      _invalid('旧版皮肤背景路径无效');
    }
    paths.add(path);
    final id = await _hash(image);
    kinds[id] = 'image';
    records[image] = id;
    config['image'] = id;
  }
  if (files.length != paths.length) _invalid('旧版皮肤包含额外文件');
  final bundle = Bundle(
    kind: 'ime',
    name: name,
    modules: {'ime': _checkConfig('ime', config, kinds)},
    assets: kinds.keys.toSet(),
    requires: const {'ime': []},
    legacy: true,
  );
  await _publishSkin(bundle, records, lib, saveSkin);
  return bundle;
}

/// The system save dialog can only authorize replacing the exact path shown.
Future<File> writeSelectedBundle(
  Bundle bundle,
  String selected,
  Library lib,
) async {
  final suffix = bundle.kind == 'ime' ? '.imeskin' : '.zyscheme';
  final exact = p.extension(selected).toLowerCase() == suffix;
  final out = File(exact ? selected : '$selected$suffix');
  await writeBundle(bundle, out, lib, overwrite: exact && await out.exists());
  return out;
}

Future<void> writeBundle(
  Bundle bundle,
  File out,
  Library lib, {
  bool overwrite = false,
}) async {
  _checkExtension(out, bundle.kind);
  _checkModules(bundle.kind, bundle.modules.keys.toSet());
  final name = _name(bundle.name);
  if (bundle.skippedModules.isNotEmpty ||
      !bundle.modules.keys.toSet().containsAll(bundle.requires.keys) ||
      bundle.assets.length + 1 > maxZipEntries ||
      isLinkedImportPath(out.path)) {
    _invalid('方案包不能导出');
  }
  final sources = <String, File>{};
  final kinds = <String, String>{};
  for (final id in bundle.assets) {
    if (!_id.hasMatch(id)) _invalid('方案包含无效的资源 ID');
    final source = lib.resolve(id);
    kinds[id] = resourceKinds[_extension(source.path)]!;
    sources[id] = source;
  }
  final modules = [
    for (final entry in bundle.modules.entries)
      {
        'id': entry.key,
        'version': 1,
        'config': _checkConfig(entry.key, entry.value, kinds),
        'requires': [...?bundle.requires[entry.key]?.map(_symbol)],
      },
  ];

  final directory = await out.absolute.parent.createTemp('deskora-bundle-');
  try {
    final temporary = File(p.join(directory.path, 'bundle.zip'));
    final encoder = ZipFileEncoder()..create(temporary.path);
    try {
      final records = <Map<String, Object?>>[];
      var total = 0;
      for (final entry in sources.entries) {
        final source = entry.value;
        final length = await source.length();
        if (length <= 0 || length > maxResourceBytes) {
          _invalid('方案包资源大小无效');
        }
        final input = await source.open();
        late final List<int> bytes;
        try {
          bytes = await input.read(length + 1);
        } finally {
          await input.close();
        }
        total += length;
        if (bytes.length != length ||
            total > maxZipBytes ||
            sha256.convert(bytes).toString() != entry.key) {
          _invalid('方案包资源超限或校验值不匹配');
        }
        final path = 'assets/${p.basename(source.path)}';
        records.add({'path': path, 'length': length, 'sha256': entry.key});
        encoder.addArchiveFile(ArchiveFile.noCompress(path, length, bytes));
      }
      final manifest = utf8.encode(
        jsonEncode({
          'version': 1,
          'kind': bundle.kind,
          'name': name,
          'modules': modules,
          'files': records,
        }),
      );
      if (manifest.length > _maxJsonBytes ||
          total + manifest.length > maxZipBytes) {
        _invalid('方案包超过导出大小限制');
      }
      encoder.addArchiveFile(
        ArchiveFile.noCompress('manifest.json', manifest.length, manifest),
      );
    } finally {
      await encoder.close();
    }
    if (isLinkedImportPath(out.path)) _invalid('导出路径不可为链接');
    if (!overwrite &&
        await FileSystemEntity.type(out.path, followLinks: false) !=
            FileSystemEntityType.notFound) {
      _invalid('“${p.basename(out.path)}”已存在，请重新选择保存位置或输入完整文件名以确认覆盖。');
    }
    await temporary.rename(out.absolute.path);
  } finally {
    await directory.delete(recursive: true);
  }
}

String _extension(String path) =>
    p.extension(path).toLowerCase().replaceFirst('.', '');

void _checkExtension(File file, String kind, {bool legacy = false}) {
  final extension = _extension(file.path);
  if (legacy && extension == 'zip') return;
  if ((kind != 'ime' || extension != 'imeskin') &&
      (kind != 'scheme' || extension != 'zyscheme')) {
    _invalid('方案包类型与扩展名不匹配');
  }
}

void _checkModules(String kind, Set<String> ids) {
  if (ids.isEmpty ||
      (kind == 'ime' && (ids.length != 1 || !ids.contains('ime')))) {
    _invalid('方案包的模块与包类型不匹配');
  }
}

Map<String, Object?> _checkConfig(
  String id,
  Map<String, Object?> config,
  Map<String, String> kinds,
) {
  final fields = _fields[id];
  if (fields == null || !fields.containsAll(config.keys)) {
    _invalid('方案包包含不支持的配置字段');
  }
  Object? check(String key, Object? value) {
    switch (key) {
      case 'image':
        return value == null ? null : _asset(value, 'image', kinds);
      case 'images':
      case 'roles':
      case 'targets':
      case 'events':
        final expected = switch (key) {
          'images' => 'image',
          'roles' => 'cursor',
          'targets' => 'icon',
          _ => 'sound',
        };
        return Map<String, String>.unmodifiable({
          for (final entry in _object(value).entries)
            _symbol(entry.key):
                key == 'events' &&
                    (entry.value == 'silent' || entry.value == 'default')
                ? entry.value as String
                : _asset(entry.value, expected, kinds),
        });
      case 'fit':
        final choices = id == 'ime'
            ? {'cover', 'contain', 'stretch', '100% 100%'}
            : {
                'cover',
                'contain',
                'stretch',
                'fill',
                'fit',
                'tile',
                'center',
                'span',
              };
        if (choices.contains(value)) return value;
      case 'light':
      case 'shade':
        if (value is num && value.isFinite && value >= 0 && value <= 100) {
          return value;
        }
      case 'size':
        if (id == 'cursor') {
          if (value is int && value >= 32 && value <= 128 && value % 16 == 0) {
            return value;
          }
          _invalid('指针尺寸无效');
        }
        continue fontSize;
      fontSize:
      case 'font':
        if (value is num && value.isFinite && value >= 0 && value <= 100) {
          return value;
        }
      case 'color':
      case 'highlight':
      case 'accent':
        if (value is String && _color.hasMatch(value)) return value;
      case 'systemDark':
      case 'appsDark':
      case 'transparency':
        if (value is bool) return value;
    }
    _invalid('方案包配置值无效');
  }

  return {
    for (final entry in config.entries)
      entry.key: check(entry.key, entry.value),
  };
}

String _asset(Object? value, String kind, Map<String, String> kinds) {
  final id = _string(value);
  if (kinds[id] != kind) _invalid('方案包缺少相符的配置资源');
  return id;
}

Future<Map<String, Object?>> _readObject(File? file) async {
  if (file == null || await file.length() > _maxJsonBytes) {
    _invalid('方案包清单缺失或超限');
  }
  return _object(jsonDecode(await file.readAsString()));
}

Map<String, Object?> _object(Object? object) {
  if (object is! Map<String, Object?>) _invalid('方案包需要 JSON 对象');
  return object;
}

List<Object?> _list(Object? object) {
  if (object is! List<Object?>) _invalid('方案包需要 JSON 数组');
  return object;
}

String _string(Object? object) {
  if (object is! String) _invalid('方案包需要文本值');
  return object;
}

String _symbol(Object? object) {
  final value = _string(object);
  if (!_token.hasMatch(value)) _invalid('方案包标识无效');
  return value;
}

String _name(Object? object) {
  final value = _string(object);
  if (value.length > 256 || value.trim().isEmpty || _control.hasMatch(value)) {
    _invalid('方案包名称无效');
  }
  return value;
}

Future<String> _hash(File file) async =>
    (await sha256.bind(file.openRead()).single).toString();
