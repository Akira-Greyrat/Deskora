import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show ArchiveFile;
import 'package:archive/archive_io.dart' show ZipFileEncoder;
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../library/store.dart';
import '../library/catalog.dart';
import '../packages/archive_io.dart';
import 'cursor_module.dart';
import 'decode.dart';
import 'roles.dart';

const _packFiles = {
  'cur',
  'ani',
  'inf',
  'png',
  'jpg',
  'jpeg',
  'gif',
  'bmp',
  'txt',
  'md',
  'url',
  'nfo',
  'json',
};
const _maxInfBytes = 256 * 1024;
const maxPreviewBytes = 64 * 1024 * 1024;

class CursorAsset {
  const CursorAsset(this.name, this.frames);

  final String name;
  final List<CursorFrame> frames;
}

class CursorSet {
  const CursorSet(
    this.name,
    this.assets,
    this.roles,
    this.conflicts, {
    this.cover,
    this.size,
  });
  final String? cover;
  final int? size;
  Map<String, Object?> get config => {
    'roles': roles,
    if (cover != null) 'image': cover,
    if (size != null) 'size': size,
  };
  Future<int> save(Library lib) {
    if (conflicts.isNotEmpty || roles.isEmpty) {
      throw const FormatException('请先分配指针角色并解决冲突');
    }
    return lib.save('cursor', name, config, {...roles.values, ?cover});
  }

  final String name;
  final Map<String, CursorAsset> assets;
  final Map<String, String> roles;
  final Set<String> conflicts;
}

Future<CursorSet> importCursorSet(Library library, String path) async {
  if (isLinkedImportPath(path)) throw const FormatException('指针包不可为链接');
  final name = p.basenameWithoutExtension(path);
  final source = File(path);
  final extension = p.extension(path).toLowerCase();
  if (extension == '.zip') {
    return withExtractedZip(
      source,
      (files) => _importFiles(library, name, files),
      extensions: _packFiles,
    );
  }
  if (cursorExtension(p.basename(path)) != null && await source.exists()) {
    return _importFiles(library, name, {p.basename(path): source});
  }

  final fromInf = extension == '.inf' && await source.exists();
  final root = fromInf ? p.dirname(path) : path;
  final files = <String, File>{};
  var entries = 0;
  Future<void> collect(Directory directory, int depth) async {
    if (depth > 32) throw const FormatException('指针文件夹层级过深');
    await for (final entry in directory.list(followLinks: false)) {
      if (++entries > maxZipEntries) {
        throw const FormatException('指针文件夹条目过多');
      }
      if (isLinkedImportPath(entry.path)) continue;
      if (entry is Directory) {
        await collect(entry, depth + 1);
      } else if (entry is File) {
        final relative = p.split(p.relative(entry.path, from: root)).join('/');
        if (_isArtwork(relative) ||
            p.basename(relative) == 'deskora.json' ||
            cursorExtension(relative) != null ||
            (fromInf
                ? entry.path == path
                : p.extension(relative).toLowerCase() == '.inf')) {
          files[relative] = entry;
        }
      }
    }
  }

  await collect(Directory(root), 0);
  return _importFiles(library, fromInf ? name : p.basename(root), files);
}

Future<Uint8List> readLimited(File file, int limit) async {
  if (isLinkedImportPath(file.path)) throw const FormatException('文件不可为链接');
  final reader = await file.open();
  try {
    final length = await reader.length();
    if (length == 0 || length > limit) throw const FormatException('文件大小超限');
    final bytes = await reader.read(length);
    if (bytes.length != length || await reader.length() != length) {
      throw const FormatException('文件内容发生变化');
    }
    return bytes;
  } finally {
    await reader.close();
  }
}

String _infText(Uint8List bytes) {
  if (bytes.length >= 2 &&
      bytes[0] + bytes[1] == 0x1fd &&
      (bytes[0] == 0xff || bytes[0] == 0xfe)) {
    if (bytes.length.isOdd) throw const FormatException('INF 编码不完整');
    final data = ByteData.sublistView(bytes);
    final endian = bytes[0] == 0xff ? Endian.little : Endian.big;
    return String.fromCharCodes([
      for (var i = 2; i < bytes.length; i += 2) data.getUint16(i, endian),
    ]);
  }
  try {
    return utf8.decode(bytes).replaceFirst('\ufeff', '');
  } on FormatException {
    return latin1.decode(bytes);
  }
}

int previewLength(CursorAsset asset) => asset.frames
    .map((frame) => frame.png)
    .toSet()
    .fold(0, (sum, png) => sum + png.length);

Future<CursorSet> _importFiles(
  Library library,
  String name,
  Map<String, File> files,
) async {
  final assets = <String, CursorAsset>{};
  final ids = <String, String>{};
  final sources = <File, String>{};
  final infs = <(String, String)>[];
  var inputBytes = 0;
  var previewBytes = 0;
  for (final MapEntry(key: relative, value: file) in files.entries) {
    if (relative.toLowerCase().endsWith('.inf')) {
      final bytes = await readLimited(file, _maxInfBytes);
      infs.add((p.posix.dirname(relative), _infText(bytes)));
      continue;
    }
    if (cursorExtension(relative) == null) continue;
    try {
      final bytes = await readLimited(file, maxResourceBytes);
      inputBytes += bytes.length;
      if (inputBytes > maxZipBytes) throw const FormatException('指针包大小超限');
      final id = sha256.convert(bytes).toString();
      if (!assets.containsKey(id)) {
        final asset = CursorAsset(relative, await decodeCursorPreview(bytes));
        previewBytes += previewLength(asset);
        if (previewBytes > maxPreviewBytes) {
          throw const FormatException('预览图像总量超限');
        }
        assets[id] = asset;
      }
      ids[relative] = id;
      sources[file] = id;
    } on FormatException catch (error) {
      throw FormatException('$relative · ${error.message}');
    }
  }
  if (sources.isEmpty) throw const FormatException('未找到 CUR 或 ANI 指针');
  final mapped = resolveCursorRoles(ids.keys, infs);
  final artwork = files.keys.where(_isArtwork).toList()..sort();
  final preview = artwork
      .where(
        (item) => RegExp(
          '预览|cover|preview|封面',
          caseSensitive: false,
        ).hasMatch(p.posix.basename(item)),
      )
      .firstOrNull;
  final key = preview ?? (artwork.length == 1 ? artwork.single : null);
  int? size;
  if (files['deskora.json'] case final meta?) {
    final data = jsonDecode(utf8.decode(await readLimited(meta, 16384)));
    if (data is Map && data['type'] == 'deskora.cursor') {
      if (data['size'] != null) size = checkedCursorSize(data['size']);
      final title = data['name'];
      if (title is String &&
          title.trim().isNotEmpty &&
          title.length <= 128 &&
          !RegExp(r'[\x00-\x1f\\/:*?"<>|]').hasMatch(title)) {
        name = title;
      }
    }
  }
  String? cover;
  if (key != null) {
    try {
      cover = await library.ingest(files[key]!);
    } on LibraryImportException {
      // A damaged optional preview should not prevent importing valid pointers.
    }
  }
  await library.ingestAll(sources);
  return CursorSet(
    name,
    assets,
    {for (final entry in mapped.roles.entries) entry.key: ids[entry.value]!},
    mapped.conflicts,
    cover: cover,
    size: size,
  );
}

Future<CursorSet> openCursorSet(Library library, int id, String name) async {
  final config = _cursorConfig(await library.loadVersion(id));
  if (config == null) throw const FormatException('方案中没有指针套件');
  final raw = config['roles'];
  if (raw is! Map) throw const FormatException('指针方案缺少角色映射');
  final assets = <String, CursorAsset>{};
  final roles = <String, String>{};
  final names = {
    for (final item in await library.catalog(kind: 'cursor'))
      item['id']: item['name'] as String,
  };
  var previewBytes = 0;
  for (final role in cursorRoles.keys) {
    final assetId = raw[role];
    if (assetId == null) continue;
    if (assetId is! String || !names.containsKey(assetId)) {
      throw const FormatException('指针方案引用的资源不可用');
    }
    if (!assets.containsKey(assetId)) {
      final frames = await decodeCursorPreview(
        await readLimited(library.resolve(assetId), maxResourceBytes),
      );
      final asset = CursorAsset(names[assetId]!, frames);
      previewBytes += previewLength(asset);
      if (previewBytes > maxPreviewBytes) {
        throw const FormatException('预览图像总量超限');
      }
      assets[assetId] = asset;
    }
    roles[role] = assetId;
  }
  return CursorSet(
    name,
    assets,
    roles,
    {},
    cover: config['image'] as String?,
    size: config['size'] as int?,
  );
}

bool _isArtwork(String path) => const {
  '.png',
  '.jpg',
  '.jpeg',
}.contains(p.posix.extension(path).toLowerCase());

Future<void> exportCursorSet(
  Library library,
  CursorSet set,
  File out, {
  bool overwrite = false,
}) async {
  if (p.extension(out.path).toLowerCase() != '.zip' ||
      isLinkedImportPath(out.path)) {
    throw const FormatException('请选择本机 ZIP 文件');
  }
  final roles = parseCursorRoles(set.roles);
  if (set.conflicts.isNotEmpty) throw const FormatException('请先解决角色冲突');
  final directory = await out.absolute.parent.createTemp('deskora-pointer-');
  try {
    final temp = File(p.join(directory.path, 'suite.zip'));
    final encoder = ZipFileEncoder()..create(temp.path);
    try {
      final meta = utf8.encode(
        jsonEncode({
          'type': 'deskora.cursor',
          'name': set.name,
          if (set.size != null) 'size': checkedCursorSize(set.size),
        }),
      );
      var total = meta.length;
      encoder.addArchiveFile(
        ArchiveFile.noCompress('deskora.json', meta.length, meta),
      );
      for (final (index, role) in cursorRoles.keys.indexed) {
        final id = roles[role];
        if (id == null) continue;
        final source = library.resolve(id);
        final bytes = readCursorAsset(source, id);
        total += bytes.length;
        if (total > maxZipBytes) throw const FormatException('套件过大');
        final filename =
            '${(index + 1).toString().padLeft(2, "0")}_$role${p.extension(source.path)}';
        encoder.addArchiveFile(
          ArchiveFile.noCompress(filename, bytes.length, bytes),
        );
      }
      if (set.cover case final id?) {
        final file = library.resolve(id);
        final bytes = await readLimited(file, maxResourceBytes);
        if (!_isArtwork(file.path) ||
            sha256.convert(bytes).toString() != id ||
            total + bytes.length > maxZipBytes) {
          throw const FormatException('套件封面无效或文件过大');
        }
        encoder.addArchiveFile(
          ArchiveFile.noCompress(
            'cover${p.extension(file.path)}',
            bytes.length,
            bytes,
          ),
        );
      }
    } finally {
      await encoder.close();
    }
    if (isLinkedImportPath(out.path) || !overwrite && await out.exists()) {
      throw const FormatException('文件已存在，请重新选择保存位置');
    }
    await temp.rename(out.absolute.path);
  } finally {
    await directory.delete(recursive: true);
  }
}

Map<String, Object?>? _cursorConfig(Map<String, Object?> record) {
  if (record['modules'] case final Map modules) {
    final cursor = modules['cursor'];
    return cursor is Map<String, Object?> ? cursor : null;
  }
  return record;
}

class SuiteInfo {
  const SuiteInfo(
    this.id,
    this.name,
    this.roles,
    this.cover,
    this.size, {
    this.schemeCopies = const [],
  });
  final int id;
  final String name;
  final Map<String, String> roles;
  final String? cover;
  final int? size;
  final List<int> schemeCopies;
  static Future<List<SuiteInfo>> list(Library library) async {
    final result = <SuiteInfo>[];
    // Older installations may have cursor files referenced only by a
    // desktop scheme. Reuse those references without copying or migrating.
    final copies = <String, List<int>>{};
    final hidden = library.hiddenCursorSchemes;
    for (final kind in ['cursor', 'scheme']) {
      for (final row in await library.versions(kind)) {
        final id = row['id'] as int;
        if (kind == 'scheme' && hidden.contains(id)) continue;
        try {
          final config = _cursorConfig(await library.loadVersion(id));
          if (config == null) continue;
          final data = CursorModule().parse(config);
          final roles = data['roles'] as Map<String, String>;
          final key = jsonEncode([
            data['size'],
            for (final role in cursorRoles.keys) roles[role],
          ]);
          final seen = copies.containsKey(key);
          final schemes = copies.putIfAbsent(key, () => []);
          if (kind == 'scheme') {
            schemes.add(id);
            if (seen) continue;
          }
          result.add(
            SuiteInfo(
              id,
              row['name'] as String,
              roles,
              data['image'] as String?,
              data['size'] as int?,
              schemeCopies: schemes,
            ),
          );
        } on FormatException {
          // One unreadable version must not make other suites inaccessible.
          continue;
        }
      }
    }
    return result;
  }
}
