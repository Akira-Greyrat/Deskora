import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart' show compute;

import '../library/png.dart';

class CursorFrame {
  const CursorFrame(this.x, this.y, this.ms, this.width, this.height, this.png);

  final int x, y, ms, width, height;
  final Uint8List png;
}

const _maxRepresentations = 256;
const _maxSteps = 4096;
const _maxAnimationPixels = 8 * 1024 * 1024;

Never _bad(String message) => throw FormatException(message);

extension on ByteData {
  int word(int at) => getUint16(at, Endian.little);
  int dword(int at) => getUint32(at, Endian.little);
  int signed(int at) => getInt32(at, Endian.little);
}

/// Decodes the largest ICO representation using the same bounded PNG/DIB
/// decoder as embedded cursor icons, while keeping CUR validation strict.
Uint8List decodeIcon(Uint8List bytes) {
  if (bytes.length < 6 || ByteData.sublistView(bytes).word(2) != 1) {
    _bad('ICO 文件头无效');
  }
  return _cursor(bytes, {}, allowIcon: true).png;
}

List<CursorFrame> decodeCursor(Uint8List bytes) =>
    decodeCursorImages(bytes).frames;

Future<List<CursorFrame>> decodeCursorPreview(Uint8List bytes) async {
  final (:frames, :embeddedPngs) = await compute(decodeCursorImages, bytes);
  for (final png in embeddedPngs) {
    try {
      final codec = await ui.instantiateImageCodec(png);
      try {
        final frame = await codec.getNextFrame();
        frame.image.dispose();
      } finally {
        codec.dispose();
      }
    } on Exception {
      throw const FormatException('指针图像无法解码');
    }
  }
  return frames;
}

/// Returns the preview frames and every embedded PNG, including representations
/// that were not chosen for preview. Callers can check the PNG pixels separately.
({List<CursorFrame> frames, Iterable<Uint8List> embeddedPngs})
decodeCursorImages(Uint8List bytes) {
  final embedded = <(int, int), Uint8List>{};
  final frames = bytes.length >= 4 && _tag(bytes, 0) == 'RIFF'
      ? _animation(bytes, embedded)
      : [_cursor(bytes, embedded)];
  return (frames: frames, embeddedPngs: embedded.values.toList());
}

String _tag(Uint8List bytes, int at) =>
    String.fromCharCodes(Uint8List.sublistView(bytes, at, at + 4));

Iterable<(String, Uint8List)> _chunks(Uint8List bytes, int at) sync* {
  final data = ByteData.sublistView(bytes);
  while (at < bytes.length) {
    if (at + 8 > bytes.length) _bad('ANI 数据块头不完整');
    final size = data.dword(at + 4);
    final end = at + 8 + size;
    if (end + (size & 1) > bytes.length) _bad('ANI 数据块越界');
    yield (_tag(bytes, at), Uint8List.sublistView(bytes, at + 8, end));
    at = end + (size & 1);
  }
}

List<CursorFrame> _animation(
  Uint8List bytes,
  Map<(int, int), Uint8List> embedded,
) {
  final data = ByteData.sublistView(bytes);
  if (bytes.length < 12 ||
      data.dword(4) + 8 != bytes.length ||
      _tag(bytes, 8) != 'ACON') {
    _bad('ANI 文件头无效');
  }

  ByteData? header, rate, sequence;
  Uint8List? list;
  for (final (tag, payload) in _chunks(bytes, 12)) {
    switch (tag) {
      case 'anih':
        if (header != null || payload.length < 36) _bad('ANI 动画头无效');
        header = ByteData.sublistView(payload);
      case 'rate':
        if (rate != null) _bad('ANI 存在重复帧时长');
        rate = ByteData.sublistView(payload);
      case 'seq ':
        if (sequence != null) _bad('ANI 存在重复帧顺序');
        sequence = ByteData.sublistView(payload);
      case 'LIST':
        if (payload.length < 4) _bad('ANI 列表头无效');
        if (_tag(payload, 0) == 'fram') {
          if (list != null) _bad('ANI 存在重复帧列表');
          list = payload;
        }
    }
  }
  if (header == null || list == null || header.dword(0) != 36) {
    _bad('ANI 缺少动画头或帧列表');
  }
  final count = header.dword(4);
  final steps = header.dword(8);
  final flags = header.dword(32);
  if (count == 0 ||
      count > _maxRepresentations ||
      steps == 0 ||
      steps > _maxSteps ||
      flags & 1 == 0 ||
      (rate != null && rate.lengthInBytes != steps * 4) ||
      (sequence == null
          ? flags & 2 != 0 || steps != count
          : sequence.lengthInBytes != steps * 4)) {
    _bad('ANI 帧数、帧顺序或帧格式无效');
  }

  final images = <CursorFrame>[];
  var pixels = 0;
  for (final (tag, payload) in _chunks(list, 4)) {
    if (tag != 'icon') continue;
    if (images.length == count) _bad('ANI 帧数与动画头不符');
    final image = _cursor(payload, embedded, allowIcon: true);
    pixels += image.width * image.height;
    if (pixels > _maxAnimationPixels) _bad('ANI 图像尺寸总量超限');
    images.add(image);
  }
  if (images.length != count) _bad('ANI 缺少动画帧');

  return List.generate(steps, (step) {
    final index = sequence?.dword(step * 4) ?? step;
    if (index >= images.length) _bad('ANI 帧序号越界');
    final ticks = rate?.dword(step * 4) ?? header!.dword(28);
    final fallback = header!.dword(28);
    final duration = ticks > 0 ? ticks : (fallback > 0 ? fallback : 6);
    final frame = images[index];
    return CursorFrame(
      frame.x,
      frame.y,
      (duration * 1000 / 60).round(),
      frame.width,
      frame.height,
      frame.png,
    );
  }, growable: false);
}

CursorFrame _cursor(
  Uint8List bytes,
  Map<(int, int), Uint8List> embedded, {
  bool allowIcon = false,
}) {
  if (bytes.length < 6) _bad('CUR 文件头不完整');
  final data = ByteData.sublistView(bytes);
  final type = data.word(2);
  final count = data.word(4);
  final tableEnd = 6 + 16 * count;
  if (data.word(0) != 0 ||
      (type != 2 && !(allowIcon && type == 1)) ||
      count == 0 ||
      count > _maxRepresentations ||
      tableEnd > bytes.length) {
    _bad('CUR 图像目录无效');
  }

  ({int x, int y, int w, int h, Uint8List bytes, _Dib? dib})? selected;
  final ranges = <(int, int)>[];
  for (var at = 6; at < tableEnd; at += 16) {
    final w = bytes[at] == 0 ? 256 : bytes[at];
    final h = bytes[at + 1] == 0 ? 256 : bytes[at + 1];
    final x = type == 2 ? data.word(at + 4) : 0;
    final y = type == 2 ? data.word(at + 6) : 0;
    final offset = data.dword(at + 12);
    final size = data.dword(at + 8);
    final end = offset + size;
    if (x >= w || y >= h) _bad('CUR 热点位于图像范围外');
    if (offset < tableEnd || end > bytes.length || size < 12) {
      _bad('CUR 图像数据越界');
    }
    ranges.add((offset, end));
    final image = Uint8List.sublistView(bytes, offset, end);
    final raw = ByteData.sublistView(image);
    final _Dib? dib;
    if (raw.getUint32(0) == 0x89504e47 && raw.getUint32(4) == 0x0d0a1a0a) {
      final key = (image.offsetInBytes, image.lengthInBytes);
      if (embedded.containsKey(key)) {
        if (raw.getUint32(16) != w || raw.getUint32(20) != h) {
          _bad('CUR 内嵌 PNG 大小无效');
        }
      } else {
        if (!validPngChunks(image) ||
            raw.getUint32(16) != w ||
            raw.getUint32(20) != h) {
          _bad('CUR 内嵌 PNG 损坏或大小无效');
        }
        embedded[key] = image;
      }
      dib = null;
    } else {
      dib = _Dib(image, w, h);
    }
    if (selected == null || w * h > selected.w * selected.h) {
      selected = (x: x, y: y, w: w, h: h, bytes: image, dib: dib);
    }
  }
  ranges.sort((a, b) => a.$1.compareTo(b.$1));
  for (var i = 1; i < ranges.length; i++) {
    if (ranges[i - 1] != ranges[i] && ranges[i - 1].$2 > ranges[i].$1) {
      _bad('CUR 图像数据重叠');
    }
  }
  final (:x, :y, :w, :h, bytes: image, :dib) = selected!;
  return CursorFrame(x, y, 0, w, h, dib?.png() ?? Uint8List.fromList(image));
}

class _Dib {
  _Dib(this.bytes, this.width, this.height)
    : data = ByteData.sublistView(bytes) {
    final header = data.dword(0);
    final core = header == 12;
    if (!{12, 40, 52, 56, 108, 124}.contains(header) || header > bytes.length) {
      _bad('CUR 位图头不受支持');
    }
    final w = core ? data.word(4) : data.signed(4);
    final h = core ? data.word(6) : data.signed(8);
    final planes = data.word(core ? 8 : 12);
    bits = data.word(core ? 10 : 14);
    final compression = core ? 0 : data.dword(16);
    final bitFields = compression == 3 && (bits == 16 || bits == 32);
    if (w != width ||
        h.abs() != height * 2 ||
        planes != 1 ||
        !{1, 4, 8, 16, 24, 32}.contains(bits) ||
        (compression != 0 && !bitFields)) {
      _bad('CUR 位图尺寸或像素格式无效');
    }
    topDown = h < 0;
    final colorCount = core ? 0 : data.dword(32);
    paletteCount = colorCount == 0 && bits <= 8 ? 1 << bits : colorCount;
    paletteStride = core ? 3 : 4;
    palette = header + (bitFields && header == 40 ? 12 : 0);
    if (bits <= 8 && paletteCount > 1 << bits) _bad('CUR 颜色表超限');
    pixels = palette + paletteCount * paletteStride;
    stride = ((width * bits + 31) ~/ 32) * 4;
    maskStride = ((width + 31) ~/ 32) * 4;
    opacity = pixels + stride * height;
    final maskSize = maskStride * height;
    final maskBytes = bytes.length - opacity;
    if (maskBytes < 0 ||
        (maskBytes < maskSize && (bits != 32 || maskBytes != 0))) {
      _bad('CUR 位图像素或透明掩码被截断');
    }
    hasMask = maskBytes >= maskSize;
    if (bitFields) {
      final masks = [data.dword(40), data.dword(44), data.dword(48)];
      if (header >= 56 && data.dword(52) != 0) masks.add(data.dword(52));
      var used = 0;
      for (final mask in masks) {
        if (mask == 0 || mask >= 1 << bits || (used & mask) != 0) {
          _bad('CUR 位图颜色掩码无效');
        }
        channels.add(_channel(mask));
        used |= mask;
      }
    } else if (bits == 16) {
      channels.addAll([_channel(0x7c00), _channel(0x03e0), _channel(0x001f)]);
    }
    if (bits <= 8) {
      for (var row = 0; row < height; row++) {
        for (var x = 0; x < width; x++) {
          if (_paletteIndex(pixels + row * stride, x) >= paletteCount) {
            _bad('CUR 位图颜色索引越界');
          }
        }
      }
    }
  }

  final Uint8List bytes;
  final ByteData data;
  final int width, height;
  late final int bits, palette, paletteCount, paletteStride;
  late final int pixels, stride, opacity, maskStride;
  late final bool topDown, hasMask;
  final channels = <int Function(int)>[];

  int _paletteIndex(int start, int x) {
    final position = x * bits;
    return (bytes[start + position ~/ 8] >> (8 - bits - position % 8)) &
        ((1 << bits) - 1);
  }

  int Function(int) _channel(int mask) {
    var shift = 0;
    while ((mask >> shift) & 1 == 0) {
      shift++;
    }
    final max = mask >> shift;
    if (max & (max + 1) != 0) _bad('CUR 位图颜色掩码不连续');
    return (pixel) => ((pixel & mask) >> shift) * 255 ~/ max;
  }

  Uint8List png() {
    final rows = Uint8List((1 + width * 4) * height);
    var hasAlpha = false;
    for (var y = 0; y < height; y++) {
      final row = topDown ? y : height - y - 1;
      final start = pixels + row * stride;
      var out = y * (1 + width * 4) + 1;
      for (var x = 0; x < width; x++, out += 4) {
        if (channels.isNotEmpty) {
          final pixel = bits == 16
              ? data.word(start + x * 2)
              : data.dword(start + x * 4);
          for (final (index, channel) in channels.indexed) {
            rows[out + index] = channel(pixel);
          }
        } else {
          final at = bits <= 8
              ? palette + _paletteIndex(start, x) * paletteStride
              : start + x * (bits ~/ 8);
          rows[out] = bytes[at + 2];
          rows[out + 1] = bytes[at + 1];
          rows[out + 2] = bytes[at];
          if (bits == 32) rows[out + 3] = bytes[at + 3];
        }
        hasAlpha |= rows[out + 3] != 0;
      }
    }

    if (!hasAlpha) {
      for (var y = 0; y < height; y++) {
        final row = topDown ? y : height - y - 1;
        for (var x = 0; x < width; x++) {
          final masked =
              hasMask &&
              bytes[opacity + row * maskStride + x ~/ 8] & (128 >> (x % 8)) !=
                  0;
          rows[y * (1 + width * 4) + 4 + x * 4] = masked ? 0 : 255;
        }
      }
    }

    final png = BytesBuilder(copy: false)
      ..add([137, 80, 78, 71, 13, 10, 26, 10]);
    final header = ByteData(13)
      ..setUint32(0, width)
      ..setUint32(4, height)
      ..setUint8(8, 8)
      ..setUint8(9, 6);
    void addChunk(String tag, List<int> bytes) {
      final length = ByteData(4)..setUint32(0, bytes.length);
      final body = Uint8List.fromList([...tag.codeUnits, ...bytes]);
      final crc = ByteData(4)..setUint32(0, getCrc32(body));
      png
        ..add(length.buffer.asUint8List())
        ..add(body)
        ..add(crc.buffer.asUint8List());
    }

    addChunk('IHDR', header.buffer.asUint8List());
    addChunk('IDAT', zlib.encode(rows));
    addChunk('IEND', []);
    return png.takeBytes();
  }
}
