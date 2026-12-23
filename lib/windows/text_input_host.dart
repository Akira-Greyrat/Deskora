import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart' show using;
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart';

import '../apply/module.dart';
import '../ime/draft.dart';
import '../library/store.dart';
import 'capabilities.dart';

class TextInputHost implements PlatformAdapter {
  // No system target is eligible, including requests from old journals.
  @override
  Future<Snap> capture(Target target) async =>
      throw UnsupportedError('输入法仅支持手动设置');
  @override
  Future<void> write(Target target) async =>
      throw UnsupportedError('输入法仅支持手动设置');
  @override
  Future<void> restore(Target target, Snap before) async =>
      throw UnsupportedError('输入法仅支持手动还原');
  @override
  Future<bool> verify(Target target) async => false;

  static bool openSettings() =>
      Platform.isWindows &&
      using(
        (arena) =>
            ShellExecute(
              null,
              arena.pcwstr('open'),
              arena.pcwstr('ms-settings:personalization-textinput'),
              null,
              null,
              SW_SHOWNORMAL,
            ).address >
            32,
      );

  static String? _read(String branch, String name) {
    if (!Platform.isWindows) throw const OSError();
    return using((arena) {
      const root = r'Software\Microsoft\TabletTip\1.7';
      final key = branch.isEmpty ? root : '$root\\$branch';
      final data = arena<Uint16>(32768);
      final size = arena<Uint32>()..value = 65536;
      final status = RegGetValue(
        HKEY_CURRENT_USER,
        arena.pcwstr(key),
        arena.pcwstr(name),
        RRF_RT_REG_SZ,
        null,
        data,
        size,
      );
      if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) {
        return null;
      }
      if (status != ERROR_SUCCESS || size.value < 2 || size.value.isOdd) {
        throw OSError('读取失败', status);
      }
      return String.fromCharCodes(data.asTypedList(size.value ~/ 2 - 1));
    });
  }
}

typedef ImeGuide = ({File file, File? picture, String text});

Future<ImeGuide> recordImeGuide(
  Library lib,
  ImeDraft draft,
  Host host, {
  String? Function(String, String) read = TextInputHost._read,
}) async {
  final saved = await draft.materialize(lib);
  final source = saved.image == null ? null : lib.resolve(saved.image!);
  final folder = await lib.backups.createTemp(
    'ime-${DateTime.now().millisecondsSinceEpoch}-',
  );
  final picture = await source?.copy(
    p.join(folder.path, 'background${p.extension(source.path)}'),
  );
  String original(String branch, String name) {
    try {
      return read(branch, name) ?? '未设置';
    } on OSError {
      return '无法读取';
    }
  }

  final support = imeSupport(host);
  final fields = {
    'image': '背景图片　${picture?.path ?? "无"}',
    'fit':
        '图片适配　${switch (saved.fit) {
          'cover' => '填充',
          'contain' => '适应',
          _ => '拉伸',
        }}',
    'light': '图片亮度　${saved.light}%',
    'color': '候选文字　${saved.color}',
    'size': '窗口高度　${['小', '中', '大'][saved.size]}',
    'font': '文字大小　${saved.font} px',
    'shade': '蒙层强度　${saved.shade}%',
    'highlight': '选中背景　${saved.highlight}',
  };
  const branches = {
    'SelectedThemeLight': '浅色',
    'SelectedThemeDark': '深色',
    'UserCustomTheme': '自定义',
  };
  final text = [
    ...ImeConditions(host).details,
    '',
    if (support['image'] == Support.preview)
      '当前仅可预览。简体中文候选窗主题需要新版微软拼音。'
    else
      '在「文本输入」中编辑自定义主题，选择简体中文候选窗。以下为预览值，系统档位以设置页为准。',
    '',
    for (final field in fields.entries)
      '${support[field.key] == Support.assisted ? "手动参考" : "仅预览"} · ${field.value}',
    '',
    '设置前的原值 · ${DateTime.now().toString().split(".").first}',
    '主题名称　${original("", "SelectedThemeName")}',
    for (final entry in branches.entries) ...[
      '${entry.value}图片　${original(entry.key, "ChineseSimplifiedImeBackgroundImagePath")}',
      '${entry.value}建议文字色　${original(entry.key, "SuggestionTextColor")}',
    ],
    '',
    '更改前请截屏记录原主题和未列出的参数，另存原图。未设置或无法读取时请以设置页为准。',
    '手动还原时重新选择原主题。若原来使用自定义主题，请重新选择原图并按截图恢复参数，保存后实际打字确认。',
    '同时检查触摸键盘和表情面板。此记录不含原图或桌面主题文件，切回默认可能保留自定义配置。',
  ].join('\n');
  final file = await File(p.join(folder.path, '输入法设置.txt'))
      .writeAsString(text, flush: true);
  return (file: file, picture: picture, text: text);
}
