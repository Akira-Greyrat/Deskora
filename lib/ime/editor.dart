import '../apply/review_view.dart';
import '../apply/runtime.dart';

import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flex_color_picker/flex_color_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';
import 'package:path/path.dart' as p;

import '../library/import_view.dart';
import '../library/catalog.dart';
import '../library/store.dart';
import '../packages/format.dart';
import '../shell/controls.dart';
import '../shell/workspace.dart';
import '../windows/text_input_host.dart';
import 'draft.dart';
import 'preview.dart';

Future<ImportResult> importSkin(File file, Library library) async {
  final bundle = await readBundle(file, library, saveSkin: true);
  if (bundle.kind != 'ime') {
    return ImportResult(
      p.basename(file.path),
      ImportStatus.unsupported,
      detail: '请导入单项皮肤',
    );
  }
  if (bundle.modules['ime'] == null) {
    return ImportResult(
      bundle.name,
      ImportStatus.unsupported,
      detail: _unsupportedImeModule(bundle),
    );
  }
  return ImportResult(bundle.name, ImportStatus.success, detail: '已存入我的皮肤');
}

String _unsupportedImeModule(Bundle bundle) {
  final version = bundle.skippedModules['ime'];
  return version == null ? '皮肤包缺少输入法模块。' : '暂不支持输入法皮肤模块版本 $version。';
}

typedef _Skin = ({String name, ImeDraft draft});

String _digest(Uint8List bytes) => sha256.convert(bytes).toString();

// Template files are immutable during one run. Cache only their identifiers.
final _templateIds = <String, String>{};
Future<String> _templateId(String path) async {
  final hit = _templateIds[path];
  if (hit != null) return hit;
  final bytes = await rootBundle.load(path);
  return _templateIds[path] = await compute(
    _digest,
    Uint8List.sublistView(bytes),
  );
}

class ImeEditor extends StatefulWidget {
  const ImeEditor({
    super.key,
    required this.library,
    this.onNavigate,
    this.canNavigateAway,
    this.initialPage = '输入法皮肤',
  });
  final Library? library;
  final ValueChanged<String>? onNavigate;
  final bool Function(String)? canNavigateAway;
  final String initialPage;
  @override
  State<ImeEditor> createState() => _ImeEditorState();
}

class _ImeEditorState extends State<ImeEditor> {
  Library get lib => widget.library!;
  late _Skin skin = (
    name: templates.keys.first,
    draft: ImeDraft.template(templates.keys.first),
  );
  late _Skin original;
  final undo = <_Skin>[], redo = <_Skin>[];
  ImeDraft get d => skin.draft;
  late final AppLifecycleListener lifecycle;
  bool busy = false, asking = false;
  String? drag;
  bool dragRecorded = false;
  final favorites = <String>{};
  int _favoriteRead = 0;
  String? _backgroundKey;
  ImageProvider? _backgroundImage;

  @override
  void initState() {
    super.initState();
    original = skin;
    lifecycle = AppLifecycleListener(
      onExitRequested: () async =>
          await leave() ? AppExitResponse.exit : AppExitResponse.cancel,
    );
    if (widget.library != null) {
      refreshFavorites();
      if (widget.initialPage != '输入法皮肤') {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) navigate(widget.initialPage);
        });
      }
    }
  }

  @override
  void dispose() {
    lifecycle.dispose();
    super.dispose();
  }

  void notice(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<bool> run(Future<void> Function() action) async {
    if (busy) return false;
    busy = true;
    try {
      await action();
      return true;
    } on FormatException catch (e) {
      notice(e.message);
    } on LibraryImportException {
      notice('无法导入，请检查 JPG 或 PNG 文件是否完整且不超过 32 MB。');
    } catch (e) {
      notice('操作失败，请检查文件和本地资源库。');
      debugPrint('皮肤操作失败：${e.runtimeType}');
    } finally {
      busy = false;
    }
    return false;
  }

  bool same(_Skin a, _Skin b) =>
      a.name == b.name && mapEquals(a.draft.toMap(), b.draft.toMap());
  void edit(_Skin next, {String? key}) {
    if (!mounted || same(next, skin)) return;
    setState(() {
      final dragging = drag != null && drag == key;
      if (!dragging || !dragRecorded) {
        undo.add(skin);
        if (undo.length > 100) undo.removeAt(0);
      }
      dragRecorded = dragging;
      redo.clear();
      skin = next;
    });
  }

  void change(String key, Object value) {
    edit((
      name: skin.name,
      draft: ImeDraft.fromMap({...d.toMap(), key: value}),
    ), key: key);
  }

  void move(List<_Skin> from, List<_Skin> to) {
    if (from.isNotEmpty) {
      setState(() {
        to.add(skin);
        skin = from.removeLast();
      });
    }
  }

  Future<T?> dialog<T>(String title, WidgetBuilder content) =>
      Controls.dialog<T>(
        context,
        (ctx) => Material(
          color: Colors.transparent,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: .min,
              crossAxisAlignment: .stretch,
              children: [
                Text(
                  title,
                  style: const TextStyle(fontSize: 18, fontWeight: .bold),
                ),
                const SizedBox(height: 14),
                content(ctx),
              ],
            ),
          ),
        ),
      );
  Future<String?> choice(String title, List<String> items, {String? message}) =>
      dialog<String>(
        title,
        (ctx) => Column(
          mainAxisSize: .min,
          crossAxisAlignment: .stretch,
          children: [
            if (message != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(message),
              ),
            for (final item in items)
              TextButton(
                onPressed: () => Navigator.pop(ctx, item),
                child: Text(item),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
          ],
        ),
      );

  Future<bool> save() async {
    if (widget.library == null) {
      notice('无法打开本地资源库，草稿仍在编辑器中。');
      return false;
    }
    return run(() async {
      final current = skin;
      await current.draft.save(lib, current.name);
      original = current;
      notice('已保存到「我的皮肤」');
    });
  }

  Future<bool> leave() async {
    if (busy || asking) return false;
    if (same(skin, original)) return true;
    asking = true;
    try {
      const discard = '放弃';
      const persist = '保存';
      final result = await dialog<String>(
        '保存对「${skin.name}」的修改？',
        (ctx) => Wrap(
          alignment: .end,
          spacing: 8,
          runSpacing: 8,
          children: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, discard),
              child: const Text(discard),
            ),
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, persist),
              child: const Text(persist),
            ),
          ],
        ),
      );
      return result == discard || (result == persist && await save());
    } finally {
      asking = false;
    }
  }

  Future<void> navigate(String label) async {
    if (label == '输入法皮肤') return;
    if (widget.library != null) {
      if (label == '我的皮肤') {
        await openSaved();
        return;
      }
      if (label == '灵感模板') {
        await chooseTemplate();
        return;
      }
    }
    final leavesEditor = widget.canNavigateAway?.call(label) ?? true;
    if (!leavesEditor || await leave()) {
      if (mounted) widget.onNavigate?.call(label);
    }
  }

  Future<void> openSaved() async {
    final rows = await lib.versions('ime');
    if (!mounted) return;
    final id = await dialog<int>(
      '我的皮肤',
      (ctx) => SizedBox(
        height: 320,
        child: ListView.builder(
          itemCount: rows.isEmpty ? 2 : rows.length + 1,
          itemBuilder: (_, index) {
            if (index == 0) {
              return TextButton.icon(
                onPressed: () => Navigator.pop(ctx, -1),
                icon: const Icon(FLucideIcons.upload),
                label: const Text('导入皮肤 · IMESKIN / 旧版 ZIP'),
              );
            }
            if (rows.isEmpty) {
              return const Center(child: Text('保存草稿后可在这里重新打开。'));
            }
            final row = rows[index - 1];
            return ListTile(
              title: Text('${row['name']}', overflow: .ellipsis),
              trailing: Text('v${row['id']}'),
              onTap: () => Navigator.pop(ctx, row['id']),
            );
          },
        ),
      ),
    );
    if (id == null || !mounted) return;
    if (id == -1) {
      await pick(skinOnly: true);
      return;
    }
    final data = await lib.loadVersion(id);
    if (mounted && await leave() && mounted) {
      setState(() {
        original = skin = (
          draft: ImeDraft.fromMap(data),
          name: rows.firstWhere((r) => r['id'] == id)['name'] as String,
        );
        undo.clear();
        redo.clear();
      });
    }
  }

  Future<void> pick({bool skinOnly = false}) => run(() async {
    final file = await openFile(
      acceptedTypeGroups: [
        if (!skinOnly)
          const XTypeGroup(label: '背景图片', extensions: ['jpg', 'jpeg', 'png']),
        const XTypeGroup(label: '输入法皮肤', extensions: ['imeskin', 'zip']),
      ],
    );
    if (file == null) return;
    final source = File(file.path);
    if (['.zip', '.imeskin'].contains(p.extension(file.path).toLowerCase())) {
      final bundle = await readBundle(source, lib);
      if (bundle.kind != 'ime') throw const FormatException('请打开单项输入法皮肤。');
      final data = bundle.modules['ime'];
      if (data == null) {
        notice(_unsupportedImeModule(bundle));
        return;
      }
      edit((name: bundle.name, draft: ImeDraft.fromMap(data)));
      notice('已载入皮肤，保存草稿后可重复使用。');
    } else if ([
      '.jpg',
      '.jpeg',
      '.png',
    ].contains(p.extension(file.path).toLowerCase())) {
      change('image', await lib.ingest(source));
    } else {
      throw const FormatException('暂不支持其他输入法的专有格式。');
    }
  });
  Future<void> export() => run(() async {
    final current = skin;
    final draft = await current.draft.materialize(lib);
    final bytes = draft.image == null
        ? 0
        : await lib.resolve(draft.image!).length();
    if (!mounted) return;
    if (await choice(
          '打包分享',
          ['导出 .imeskin'],
          message:
              '${current.name} · 微软拼音模拟预览\n${bytes == 0 ? "仅含参数 · 无图片" : "含背景原图 · ${(bytes / 1024).toStringAsFixed(1)} KB。原图可能包含拍摄信息。"}',
        ) ==
        null) {
      return;
    }
    final target = await getSaveLocation(
      suggestedName: '皮肤.imeskin',
      acceptedTypeGroups: [
        const XTypeGroup(label: '输入法皮肤', extensions: ['imeskin']),
      ],
    );
    if (target == null) return;
    await writeSelectedBundle(draft.bundle(current.name), target.path, lib);
    notice('皮肤已导出');
  });
  Future<void> assist() => run(() async {
    final guide = await recordImeGuide(lib, d, desktopCoordinator(lib).host);
    if (!mounted) return;
    String? status;
    await dialog<void>(
      '手动设置微软拼音',
      (ctx) => StatefulBuilder(
        builder: (_, update) => Column(
          crossAxisAlignment: .stretch,
          children: [
            if (guide.picture != null)
              OutlinedButton(
                onPressed: () async {
                  await Clipboard.setData(
                    ClipboardData(text: guide.picture!.path),
                  );
                  if (ctx.mounted) update(() => status = '已复制图片路径');
                },
                child: const Text('复制图片路径'),
              ),
            const SizedBox(height: 10),
            SelectableText(guide.text),
            const Divider(),
            SelectableText('本机记录（含原值和路径，请勿分享）\n${guide.file.path}'),
            if (status != null)
              Text(status!, style: const TextStyle(fontWeight: .bold)),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: () {
                final opened = TextInputHost.openSettings();
                update(
                  () => status = opened
                      ? '待确认 · 请用微软拼音实际打字检查'
                      : '打开失败，请前往 Windows 设置 → 个性化 → 文本输入',
                );
              },
              child: const Text('打开文本输入设置'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('关闭'),
            ),
          ],
        ),
      ),
    );
  });
  Future<void> gallery() async {
    final rows = await lib.catalog(kind: 'image');
    if (!mounted) return;
    final id = await dialog<String>(
      '背景图库',
      (ctx) => SizedBox(
        height: 320,
        child: ListView.builder(
          itemCount: rows.length + 1,
          itemBuilder: (_, index) {
            if (index == 0) {
              return TextButton(
                onPressed: () => Navigator.pop(ctx, 'file'),
                child: const Text('从电脑选择 JPG / PNG'),
              );
            }
            final row = rows[index - 1];
            final id = row['id'] as String;
            File? file;
            try {
              file = lib.resolve(id);
            } on FileSystemException {
              file = null;
            } on ArgumentError {
              file = null;
            }
            return ListTile(
              enabled: file != null,
              title: Text('${row['name']}', overflow: .ellipsis),
              leading: file == null
                  ? const Icon(FLucideIcons.imageOff)
                  : Image.file(
                      file,
                      width: 64,
                      height: 44,
                      fit: .cover,
                      cacheWidth: 128,
                      errorBuilder: (_, _, _) =>
                          const Icon(FLucideIcons.imageOff),
                    ),
              subtitle: file == null ? const Text('文件已移动或损坏') : null,
              onTap: file == null ? null : () => Navigator.pop(ctx, id),
            );
          },
        ),
      ),
    );
    if (!mounted || id == null) return;
    if (id == 'file') {
      await pick();
    } else {
      change('image', id);
    }
  }

  Future<void> rename() async {
    String name = skin.name;
    final next = await dialog<String>(
      '重命名',
      (ctx) => Column(
        mainAxisSize: .min,
        children: [
          TextFormField(
            initialValue: name,
            maxLength: 256,
            autofocus: true,
            onChanged: (s) => name = s,
            onFieldSubmitted: (s) => Navigator.pop(ctx, s),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, name),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (next == null) return;
    final trimmed = next.trim();
    if (trimmed.isEmpty ||
        trimmed.length > 256 ||
        RegExp(r'[\x00-\x1F\x7F]').hasMatch(trimmed)) {
      notice('请输入 1–256 个字符的皮肤名称。');
      return;
    }
    edit((name: trimmed, draft: d));
  }

  Future<void> colorPicker(String label, String key, String value) async {
    Color selected = parseHex(value);
    final result = await dialog<Color>(
      label,
      (ctx) => Column(
        mainAxisSize: .min,
        children: [
          ColorPicker(
            color: selected,
            onColorChanged: (v) => selected = v,
            pickersEnabled: const {
              ColorPickerType.primary: true,
              ColorPickerType.accent: false,
              ColorPickerType.wheel: true,
            },
            showColorCode: true,
            colorCodeHasColor: true,
            enableShadesSelection: true,
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, selected),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (result != null) {
      change(
        key,
        '#${result.toARGB32().toRadixString(16).substring(2).toUpperCase()}',
      );
    }
  }

  void applyTemplate(String name) =>
      edit((name: name, draft: ImeDraft.template(name)));

  Future<void> chooseTemplate() async {
    final selected = await dialog<String>(
      '灵感模板',
      (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          GridView.count(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            crossAxisCount: 2,
            mainAxisSpacing: 10,
            crossAxisSpacing: 12,
            mainAxisExtent: 113,
            children: [
              for (final entry in templates.entries)
                TextButton(
                  key: ValueKey('template-${entry.key}'),
                  onPressed: () => Navigator.pop(ctx, entry.key),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.all(4),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(11),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(9),
                          child: Image.asset(
                            entry.value.$1,
                            fit: BoxFit.cover,
                            cacheWidth: 360,
                          ),
                        ),
                      ),
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              entry.key,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (entry.value.$1 == d.image)
                            const Icon(FLucideIcons.circleCheck, size: 16),
                        ],
                      ),
                    ],
                  ),
                ),
            ],
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (selected != null) applyTemplate(selected);
  }

  Future<void> refreshFavorites() async {
    final token = ++_favoriteRead;
    try {
      final rows = await lib.search(kind: 'image', favoritesOnly: true);
      final ids = rows.map((row) => row['id']).toSet();
      final names = <String>{};
      if (ids.isNotEmpty) {
        for (final entry in templates.entries) {
          if (!mounted || token != _favoriteRead) return;
          final id = await _templateId(entry.value.$1);
          if (ids.contains(id)) names.add(entry.key);
        }
      }
      if (mounted && token == _favoriteRead) {
        setState(
          () => favorites
            ..clear()
            ..addAll(names),
        );
      }
    } catch (error) {
      debugPrint('读取模板收藏失败：${error.runtimeType}');
    }
  }

  Future<void> toggleFavorite(String name) async {
    if (widget.library == null) {
      setState(() {
        if (!favorites.remove(name)) favorites.add(name);
      });
      return;
    }
    await run(() async {
      final asset = (await ImeDraft.template(name).materialize(lib)).image!;
      await lib.favorite(asset, !favorites.contains(name));
      await refreshFavorites();
    });
  }

  ImageProvider? get background {
    final image = d.image;
    if (image == null) return null;
    if (image == _backgroundKey) return _backgroundImage;
    try {
      final ImageProvider source = d.builtin
          ? AssetImage(image)
          : ResizeImage(
              FileImage(lib.resolve(image)),
              width: 1600,
              height: 1000,
              policy: ResizeImagePolicy.fit,
            );
      _backgroundKey = image;
      return _backgroundImage = source;
    } on FileSystemException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  Widget field(String label, Widget control) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 4),
    child: Row(
      children: [
        SizedBox(
          width: 76,
          child: Text(label, style: const TextStyle(fontSize: 13)),
        ),
        Expanded(child: control),
      ],
    ),
  );

  Widget adjust(
    String label,
    String key,
    num value,
    int min,
    int max,
    String unit,
  ) => field(
    label,
    Row(
      children: [
        Expanded(
          child: Listener(
            key: ValueKey(key),
            onPointerDown: (_) {
              drag = key;
              dragRecorded = false;
            },
            onPointerUp: (_) => drag = null,
            onPointerCancel: (_) => drag = null,
            child: Controls.slider((value - min) / (max - min), (v) {
              final scaled = min + v * (max - min);
              change(
                key,
                key == 'font' ? (scaled * 10).round() / 10 : scaled.round(),
              );
            }),
          ),
        ),
        SizedBox(
          width: 48,
          child: Text(
            '${value.toStringAsFixed(value % 1 == 0 ? 0 : 1)}$unit',
            textAlign: .end,
          ),
        ),
      ],
    ),
  );

  Widget colorField(String label, String key, String value) => field(
    label,
    Align(
      alignment: .centerRight,
      child: OutlinedButton.icon(
        onPressed: () => colorPicker(label, key, value),
        icon: Icon(FLucideIcons.square, color: parseHex(value), size: 16),
        label: Text(value),
      ),
    ),
  );

  Widget settings(ImageProvider? image) => SettingsPane([
    SettingGroup(
      '背景图片',
      FLucideIcons.image,
      Column(
        children: [
          if (image != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Stack(
                children: [
                  Image(
                    image: image,
                    width: double.infinity,
                    height: 92,
                    fit: .cover,
                    errorBuilder: (_, _, _) => const SizedBox(
                      height: 92,
                      child: Center(child: Text('无法加载背景图片')),
                    ),
                  ),
                  if (widget.library != null)
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: FilledButton.tonalIcon(
                        onPressed: gallery,
                        icon: const Icon(FLucideIcons.imagePlus, size: 15),
                        label: const Text('更换图片'),
                      ),
                    ),
                ],
              ),
            )
          else if (widget.library != null)
            OutlinedButton.icon(
              onPressed: gallery,
              icon: const Icon(FLucideIcons.imagePlus),
              label: const Text('选择图片'),
            ),
          field(
            '图片适配',
            Controls.select(
              const {'填充': 'cover', '适应': 'contain', '拉伸': '100% 100%'},
              d.fit,
              (v) => change('fit', v),
            ),
          ),
          adjust('图片亮度', 'light', d.light, 0, 100, '%'),
          adjust('蒙层强度', 'shade', d.shade, 0, 90, '%'),
        ],
      ),
    ),
    SettingGroup(
      '文字配色',
      FLucideIcons.palette,
      Column(
        children: [
          colorField('候选文字', 'color', d.color),
          colorField('选中背景', 'highlight', d.highlight),
        ],
      ),
    ),
    SettingGroup(
      '候选窗口',
      FLucideIcons.scaling,
      Column(
        children: [
          field(
            '窗口高度',
            Controls.select(
              const {'小': 0, '中': 1, '大': 2},
              d.size,
              (v) => change('size', v),
            ),
          ),
          adjust('文字大小', 'font', d.font, 14, 26, 'px'),
        ],
      ),
    ),
    SettingGroup(
      '设置与应用',
      FLucideIcons.settings2,
      Column(
        crossAxisAlignment: .stretch,
        children: [
          OutlinedButton.icon(
            onPressed: () => edit((
              name: skin.name,
              draft: ImeDraft.fromMap({'image': d.image}),
            )),
            icon: const Icon(FLucideIcons.rotateCcw, size: 16),
            label: const Text('重置设置'),
          ),
          const SizedBox(height: 8),
          if (widget.library != null)
            OutlinedButton(
              onPressed: () => run(() async {
                final current = skin;
                final draft = await current.draft.materialize(lib);
                if (mounted) {
                  await Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ReviewView(
                        bundle: draft.bundle(current.name),
                        coordinator: desktopCoordinator(lib),
                      ),
                    ),
                  );
                }
              }),
              child: const Text('查看变更'),
            ),
          if (widget.library != null)
            OutlinedButton.icon(
              onPressed: assist,
              icon: const Icon(FLucideIcons.settings2, size: 16),
              label: const Text('手动设置与还原指南'),
            ),
          const Text(
            '当前仅支持预览。系统应用需先在独立 Windows 环境验证。',
            style: TextStyle(fontSize: 12),
          ),
        ],
      ),
    ),
  ]);

  Widget templateCard(String name, String path, double imageHeight) {
    final selected = d.image == path;
    final favorite = favorites.contains(name);
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        TextButton(
          onPressed: () => applyTemplate(name),
          style: TextButton.styleFrom(
            padding: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
            ),
          ),
          child: Semantics(
            label: name,
            selected: selected,
            child: Container(
              padding: const EdgeInsets.all(2),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: selected ? ocean : Colors.transparent,
                  width: 2,
                ),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Stack(
                  children: [
                    Image.asset(
                      path,
                      cacheWidth: 440,
                      width: double.infinity,
                      height: imageHeight,
                      fit: .cover,
                    ),
                    if (selected)
                      const Positioned(
                        right: 6,
                        top: 6,
                        child: Icon(
                          FLucideIcons.circleCheck,
                          color: Colors.white,
                          size: 20,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
        Row(
          children: [
            Expanded(
              child: Text(
                name,
                maxLines: 1,
                overflow: .ellipsis,
                style: TextStyle(
                  color: selected ? ocean : ink,
                  fontWeight: selected ? .bold : .normal,
                ),
              ),
            ),
            Controls.action(
              favorite ? '取消收藏$name' : '收藏$name',
              FLucideIcons.heart,
              () => toggleFavorite(name),
            ),
          ],
        ),
      ],
    );
  }

  Widget templateStrip(double width, double height) {
    final visible = width < 470 ? 2 : 4;
    final cardWidth = (width - 10 * (visible - 1)) / visible;
    return Column(
      crossAxisAlignment: .stretch,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                '灵感模板',
                style: TextStyle(fontSize: 17, fontWeight: .bold),
              ),
            ),
            TextButton(onPressed: chooseTemplate, child: const Text('查看全部 ›')),
          ],
        ),
        SizedBox(
          height: height + 58,
          child: ListView.separated(
            scrollDirection: .horizontal,
            itemCount: templates.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (_, i) {
              final entry = templates.entries.elementAt(i);
              return SizedBox(
                width: cardWidth,
                child: templateCard(entry.key, entry.value.$1, height),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget historyButton(String text, IconData icon, VoidCallback? callback) =>
      callback == null
      ? IconButton(onPressed: null, icon: Icon(icon, semanticLabel: text))
      : Controls.action(text, icon, callback);

  Widget toolbarButton(
    String text,
    IconData icon,
    VoidCallback? callback, {
    bool primary = false,
  }) {
    if (MediaQuery.sizeOf(context).width < 1130) {
      return callback == null
          ? IconButton(onPressed: null, icon: Icon(icon, semanticLabel: text))
          : Controls.action(text, icon, callback);
    }
    return primary
        ? FilledButton.icon(
            onPressed: callback,
            icon: Icon(icon, size: 16),
            label: Text(text),
          )
        : OutlinedButton.icon(
            onPressed: callback,
            icon: Icon(icon, size: 16),
            label: Text(text),
          );
  }

  @override
  Widget build(BuildContext context) {
    final image = background;
    return Workspace(
      keyBindings: {
        if (undo.isNotEmpty)
          const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () =>
              move(undo, redo),
        if (redo.isNotEmpty) ...{
          const SingleActivator(LogicalKeyboardKey.keyY, control: true): () =>
              move(redo, undo),
          const SingleActivator(
            LogicalKeyboardKey.keyZ,
            control: true,
            shift: true,
          ): () =>
              move(redo, undo),
        },
        if (widget.library != null) ...{
          const SingleActivator(
            LogicalKeyboardKey.keyS,
            control: true,
            includeRepeats: false,
          ): save,
          const SingleActivator(
            LogicalKeyboardKey.keyO,
            control: true,
            includeRepeats: false,
          ): openSaved,
          const SingleActivator(
            LogicalKeyboardKey.keyE,
            control: true,
            includeRepeats: false,
          ): export,
        },
      },
      onNavigate: widget.onNavigate == null ? null : navigate,
      actions: [
        historyButton(
          '撤销',
          FLucideIcons.undo2,
          undo.isEmpty ? null : () => move(undo, redo),
        ),
        historyButton(
          '重做',
          FLucideIcons.redo2,
          redo.isEmpty ? null : () => move(redo, undo),
        ),
        if (widget.library != null) ...[
          const SizedBox(width: 6),
          toolbarButton('保存草稿', FLucideIcons.save, save),
          const SizedBox(width: 6),
          toolbarButton('打包分享', FLucideIcons.download, export, primary: true),
        ],
      ],
      settings: settings(image),
      child: LayoutBuilder(
        builder: (_, bounds) => Column(
          children: [
            Expanded(
              child: ImePreview(
                draft: d,
                background: image,
                name: skin.name,
                rename: rename,
              ),
            ),
            if (bounds.maxHeight >= 355) ...[
              const SizedBox(height: 12),
              templateStrip(
                bounds.maxWidth,
                (bounds.maxHeight * .15).clamp(65, 114),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
