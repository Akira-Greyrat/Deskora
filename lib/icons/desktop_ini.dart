import 'dart:convert';
import 'dart:typed_data';

Uint8List wideBytes(String text) {
  final result = ByteData(text.length * 2);
  for (var i = 0; i < text.length; i++) {
    result.setUint16(i * 2, text.codeUnitAt(i), Endian.little);
  }
  return result.buffer.asUint8List();
}

String _decode(Uint8List bytes) {
  if (bytes.length >= 2 &&
      bytes[0] == 0xff &&
      bytes[1] == 0xfe &&
      bytes.length.isEven) {
    final data = ByteData.sublistView(bytes);
    return String.fromCharCodes([
      for (var i = 2; i < bytes.length; i += 2)
        data.getUint16(i, Endian.little),
    ]);
  }
  if (bytes.length >= 3 &&
      bytes[0] == 239 &&
      bytes[1] == 187 &&
      bytes[2] == 191) {
    return utf8.decode(bytes);
  }
  // Ambiguous legacy encodings are unsafe to rewrite.
  return ascii.decode(bytes);
}

/// Preserve comments, other keys, section order and line endings. Windows
/// expects Unicode desktop.ini when icon paths contain non-ASCII characters.
Uint8List folderIconBytes(Uint8List source, String icon) {
  final text = _decode(source);
  if (text.contains('\x00') || RegExp(r'[\r\n\x00]').hasMatch(icon)) {
    throw const FormatException('文件夹配置或路径无效');
  }
  final newline = text.contains('\r\n') ? '\r\n' : '\n';
  final result = StringBuffer('\ufeff');
  var inside = false, found = false;
  final iconKey = RegExp(
    r'^\s*(iconresource|iconfile|iconindex)\s*=',
    caseSensitive: false,
  );
  void insert() => result.write('IconResource=$icon,0$newline');
  for (final line in RegExp(r'[^\r\n]*(?:\r\n|\n|\r|$)').allMatches(text)) {
    final raw = line[0]!;
    if (raw.isEmpty) continue;
    final header = raw.trim().toLowerCase();
    if (header.startsWith('[')) {
      inside = header == '[.shellclassinfo]';
      if (inside) {
        if (found) throw const FormatException('重复的文件夹配置节');
        found = true;
        result.write(raw);
        if (!raw.endsWith('\n') && !raw.endsWith('\r')) result.write(newline);
        insert();
        continue;
      }
    }
    if (!inside || !iconKey.hasMatch(raw)) result.write(raw);
  }
  if (!found) {
    if (text.isNotEmpty && !text.endsWith('\n') && !text.endsWith('\r')) {
      result.write(newline);
    }
    result.write('[.ShellClassInfo]$newline');
    insert();
  }
  return wideBytes(result.toString());
}
