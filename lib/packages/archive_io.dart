import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;

import '../library/store.dart';

const maxZipEntries = 512;
const maxZipBytes = 512 * 1024 * 1024;
const _maxEntryBytes = maxResourceBytes;
const _maxCompressedEntryBytes = _maxEntryBytes + 1024 * 1024;
const _maxHeaderBytes = 16 * 1024 * 1024;
const _maxNameBytes = 4096;
const _maxTotalNameBytes = 1024 * 1024;
const _maxDirectoryDepth = 32;
const _little = Endian.little;

final _invalidPath = RegExp(r'[\x00-\x1f\x7f<>:"|?*\\]');
final _device = RegExp(
  r'^(con|prn|aux|nul|conin\$|conout\$|(?:com|lpt)[0-9¹²³])$',
  caseSensitive: false,
);

Never _invalid(String message) => throw FormatException(message);

/// Extracts an ordinary single-disk ZIP and supplies its validated files to
/// [use]. Paths use forward slashes and files only live during that callback.
/// [extensions] is a lower-case allowlist without the leading dot.
Future<T> withExtractedZip<T>(
  File archive,
  Future<T> Function(Map<String, File>) use, {
  required Set<String> extensions,
}) async {
  if (isLinkedImportPath(archive.path)) _invalid('压缩包路径不可为链接');
  final directory = await Directory.systemTemp.createTemp('deskora-zip-');
  try {
    final input = await archive.open();
    final files = <String, File>{};
    try {
      final entries = await _readDirectory(input, extensions);
      for (final entry in entries) {
        final data = await _readEntry(input, entry);
        if (entry.name.endsWith('/')) continue;
        final file = File(
          p.joinAll([directory.path, ...entry.name.split('/')]),
        );
        await file.create(recursive: true, exclusive: true);
        await file.writeAsBytes(data);
        files[entry.name] = file;
      }
    } finally {
      await input.close();
    }
    return await use(Map.unmodifiable(files));
  } finally {
    await directory.delete(recursive: true);
  }
}

List<String> _pathParts(String name) {
  final normalized = name.endsWith('/')
      ? name.substring(0, name.length - 1)
      : name;
  final parts = normalized.split('/');
  final depth = name.endsWith('/') ? parts.length : parts.length - 1;
  if (depth > _maxDirectoryDepth) _invalid('ZIP 目录深度超限');
  for (final part in parts) {
    if (part.isEmpty ||
        part == '.' ||
        part == '..' ||
        part.length > 255 ||
        _invalidPath.hasMatch(part) ||
        part.endsWith('.') ||
        part.endsWith(' ') ||
        _device.hasMatch(part.split('.').first.trimRight())) {
      _invalid('压缩包路径无效');
    }
  }
  return parts;
}

Future<Uint8List> _read(RandomAccessFile file, int offset, int length) async {
  await file.setPosition(offset);
  final bytes = await file.read(length);
  if (bytes.length != length) _invalid('ZIP 数据不完整');
  return bytes;
}

extension on ByteData {
  int word(int at) => getUint16(at, _little);
  int dword(int at) => getUint32(at, _little);
}

/// Indexes a path by segment so long, shared prefixes are stored just once.
class _PathNode {
  _PathNode(this.name, bool directory)
    : children = directory ? <String, _PathNode>{} : null;

  final String name;
  final Map<String, _PathNode>? children;
  bool explicit = false;

  void add(List<String> parts, bool directory) {
    var node = this;
    for (final (index, part) in parts.indexed) {
      final last = index == parts.length - 1;
      final nested = !last || directory;
      final child = node.children!.putIfAbsent(
        part.toUpperCase(),
        () => _PathNode(part, nested),
      );
      if (child.name != part || (child.children != null) != nested) {
        _invalid('ZIP 路径冲突');
      }
      if (last) {
        if (child.explicit) _invalid('ZIP 路径重复');
        child.explicit = true;
      }
      node = child;
    }
  }
}

class _Entry {
  const _Entry(
    this.name,
    this.flags,
    this.method,
    this.crc,
    this.packed,
    this.size,
    this.offset,
    this.end,
  );

  final String name;
  final int flags, method, crc, packed, size, offset, end;
}

Future<List<_Entry>> _readDirectory(
  RandomAccessFile file,
  Set<String> extensions,
) async {
  final length = await file.length();
  if (length < 22 || length > maxZipBytes + 2 * _maxHeaderBytes) {
    _invalid('ZIP 文件大小无效');
  }
  final tailSize = length < 65557 ? length : 65557;
  final tail = ByteData.sublistView(
    await _read(file, length - tailSize, tailSize),
  );
  var end = tailSize - 22;
  while (end >= 0) {
    if (tail.dword(end) == 0x06054b50 &&
        end + 22 + tail.word(end + 20) == tailSize) {
      break;
    }
    end--;
  }
  if (end < 0) _invalid('ZIP 缺少结束记录');
  final count = tail.word(end + 10);
  final size = tail.dword(end + 12);
  final offset = tail.dword(end + 16);
  if (tail.word(end + 4) != 0 ||
      tail.word(end + 6) != 0 ||
      tail.word(end + 8) != count ||
      count > maxZipEntries ||
      size > _maxHeaderBytes ||
      offset + size != length - tailSize + end) {
    _invalid('ZIP 目录超限或格式不受支持');
  }
  final bytes = await _read(file, offset, size);
  final header = ByteData.sublistView(bytes);
  final paths = _PathNode('', true);
  final entries = <_Entry>[];
  var position = 0;
  var unpacked = 0;
  var totalNameBytes = 0;
  for (var i = 0; i < count; i++) {
    if (position + 46 > size || header.dword(position) != 0x02014b50) {
      _invalid('ZIP 目录条目损坏');
    }
    final flags = header.word(position + 8);
    final method = header.word(position + 10);
    final packed = header.dword(position + 20);
    final entrySize = header.dword(position + 24);
    final nameSize = header.word(position + 28);
    final extraSize = header.word(position + 30);
    final nameAt = position + 46;
    final extraAt = nameAt + nameSize;
    final next = extraAt + extraSize + header.word(position + 32);
    final attributes = header.dword(position + 38);
    final mode = attributes >> 16;
    final type = mode & 0xf000;
    final local = header.dword(position + 42);
    unpacked += entrySize;
    totalNameBytes += nameSize;
    if (totalNameBytes > _maxTotalNameBytes) _invalid('ZIP 累计路径大小超限');
    if (next > size ||
        nameSize > _maxNameBytes ||
        flags & ~0x080e != 0 ||
        (method != 0 && method != 8) ||
        (method == 0 && (packed != entrySize || flags & 6 != 0)) ||
        header.word(position + 34) != 0 ||
        local >= offset ||
        packed > _maxCompressedEntryBytes ||
        entrySize > _maxEntryBytes ||
        unpacked > maxZipBytes ||
        attributes & 0x440 != 0 ||
        (type != 0 && type != 0x8000 && type != 0x4000)) {
      _invalid('ZIP 条目超限或不受支持');
    }
    final name = utf8.decode(Uint8List.sublistView(bytes, nameAt, extraAt));
    final parts = _pathParts(name);
    final directory = name.endsWith('/');
    if (directory
        ? (entrySize != 0 || type == 0x8000)
        : (type == 0x4000 ||
              attributes & 0x10 != 0 ||
              mode & 0x49 != 0 ||
              !extensions.contains(
                p.posix.extension(name).toLowerCase().replaceFirst('.', ''),
              ))) {
      _invalid('ZIP 条目不是允许的文件类型');
    }
    paths.add(parts, directory);
    _checkExtra(header, extraAt, extraSize);
    entries.add(
      _Entry(
        name,
        flags,
        method,
        header.dword(position + 16),
        packed,
        entrySize,
        local,
        offset,
      ),
    );
    position = next;
  }
  if (position != size) _invalid('ZIP 目录长度不匹配');
  entries.sort((a, b) => a.offset.compareTo(b.offset));
  if (entries.isEmpty ? offset != 0 : entries.first.offset != 0) {
    _invalid('ZIP 起始位置无效');
  }
  return [
    for (var i = 0; i < entries.length; i++)
      _Entry(
        entries[i].name,
        entries[i].flags,
        entries[i].method,
        entries[i].crc,
        entries[i].packed,
        entries[i].size,
        entries[i].offset,
        i == entries.length - 1 ? offset : entries[i + 1].offset,
      ),
  ];
}

void _checkExtra(ByteData data, int start, int length) {
  final end = start + length;
  for (var at = start; at < end;) {
    if (at + 4 > end) _invalid('ZIP 扩展字段损坏');
    final id = data.word(at);
    final size = data.word(at + 2);
    // Timestamp and UID/GID metadata do not change paths or entry types.
    if (!{0x000a, 0x5455, 0x5855, 0x7855, 0x7875}.contains(id)) {
      _invalid('ZIP 扩展字段不受支持');
    }
    at += 4 + size;
    if (at > end) _invalid('ZIP 扩展字段损坏');
  }
}

Future<Uint8List> _readEntry(RandomAccessFile file, _Entry entry) async {
  if (entry.offset + 30 > entry.end) _invalid('ZIP 条目重叠');
  final local = ByteData.sublistView(await _read(file, entry.offset, 30));
  final nameSize = local.word(26);
  final extraSize = local.word(28);
  final body = entry.offset + 30 + nameSize + extraSize;
  final bodyEnd = body + entry.packed;
  final descriptorSize = entry.end - bodyEnd;
  final descriptor = entry.flags & 8 != 0;
  if (local.dword(0) != 0x04034b50 ||
      local.word(6) != entry.flags ||
      local.word(8) != entry.method ||
      nameSize > _maxNameBytes ||
      !_matches(local.dword(14), entry.crc, descriptor) ||
      !_matches(local.dword(18), entry.packed, descriptor) ||
      !_matches(local.dword(22), entry.size, descriptor) ||
      (descriptor
          ? descriptorSize != 12 && descriptorSize != 16
          : descriptorSize != 0)) {
    _invalid('ZIP 本地头与目录不匹配');
  }
  final metadata = await _read(file, entry.offset + 30, nameSize + extraSize);
  if (utf8.decode(Uint8List.sublistView(metadata, 0, nameSize)) != entry.name) {
    _invalid('ZIP 本地路径与目录不匹配');
  }
  _checkExtra(ByteData.sublistView(metadata), nameSize, extraSize);
  if (descriptor) {
    final data = ByteData.sublistView(
      await _read(file, bodyEnd, descriptorSize),
    );
    final at = descriptorSize - 12;
    if ((at == 4 && data.dword(0) != 0x08074b50) ||
        data.dword(at) != entry.crc ||
        data.dword(at + 4) != entry.packed ||
        data.dword(at + 8) != entry.size) {
      _invalid('ZIP 数据描述符与目录不匹配');
    }
  }
  final packed = await _read(file, body, entry.packed);
  final data = entry.method == 0 ? packed : _inflate(packed, entry.size);
  if (data.length != entry.size || getCrc32(data) != entry.crc) {
    _invalid('ZIP 解压长度或 CRC 不匹配');
  }
  return data;
}

bool _matches(int local, int central, bool descriptor) =>
    local == central || (descriptor && local == 0);

Uint8List _inflate(Uint8List bytes, int size) {
  final input = InputMemoryStream(bytes);
  final output = _BoundedOutput(size);
  final inflater = Inflate.lazy(input, output: output);
  try {
    while (inflater.inflateBlock()) {}
  } on ArchiveException {
    _invalid('ZIP Deflate 数据损坏');
  }
  if (!input.isEOS) _invalid('ZIP Deflate 包含尾随数据');
  return output.getBytes();
}

class _BoundedOutput extends OutputMemoryStream {
  _BoundedOutput(this.limit) : super(size: limit);
  final int limit;

  void _check(int count) {
    if (length + count > limit) _invalid('ZIP 实际解压长度超过声明值');
  }

  @override
  void writeByte(int value) {
    _check(1);
    super.writeByte(value);
  }

  @override
  void writeStream(InputStream stream) {
    _check(stream.length);
    super.writeStream(stream);
  }

  @override
  void writeBackReference(int distance, int count) {
    _check(count);
    super.writeBackReference(distance, count);
  }
}
