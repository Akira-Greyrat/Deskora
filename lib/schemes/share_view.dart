import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../apply/coordinator.dart';
import '../apply/review_view.dart';
import '../apply/summaries.dart';
import '../library/store.dart';
import '../packages/format.dart';
import '../shell/controls.dart';
import '../shell/desktop.dart';
import '../shell/workspace.dart';
import 'bindings.dart';
import 'composer.dart';
import 'preview.dart';

const _type = XTypeGroup(label: 'Deskora 方案', extensions: ['zyscheme']);
const _features = {
  'wallpaper': (FLucideIcons.image, '静态壁纸与屏幕绑定'),
  'ime': (FLucideIcons.keyboard, '微软拼音辅助设置'),
  'cursor': (FLucideIcons.mousePointer2, 'Windows 指针方案'),
  'icons': (FLucideIcons.folder, '桌面图标与本地绑定'),
  'colors': (FLucideIcons.palette, '系统个性化'),
  'sounds': (FLucideIcons.music, '系统声音事件'),
};

class ShareView extends StatefulWidget {
  const ShareView({
    super.key,
    required this.library,
    required this.coordinator,
    required this.onNavigate,
  });
  final Library library;
  final Coordinator coordinator;
  final ValueChanged<String> onNavigate;
  @override
  State<ShareView> createState() => _ShareState();
}

class _ShareState extends State<ShareView> with DesktopDraft<ShareView> {
  Library get library => widget.library;
  final name = TextEditingController(text: '我的桌面');
  final data = <String, Map<String, Object?>>{};
  final selected = <String>{};
  final sources = <String, String>{};
  final requirements = <String, List<String>>{};
  final skipped = <String, int>{};
  final paths = <String, String>{};
  Map<String, String> monitors = {};
  int? version;
  bool busy = false, hover = false;

  @override
  void initState() {
    super.initState();
    run(() async {
      final versions = await library.versions('scheme');
      if (versions.isNotEmpty) await open(versions.first['id'] as int);
    });
  }

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  void notice(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
    } on FormatException catch (error) {
      notice(error.message);
    } catch (_) {
      notice('操作未完成，请检查方案内容、资源和保存位置。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> navigate(String target) async {
    if (!busy && target != '我的方案' && await leave() && mounted) {
      widget.onNavigate(target);
    }
  }

  Map<String, Map<String, Object?>> get included => {
    for (final id in selected) id: data[id]!,
  };
  Bundle bundle() => compose(name.text, [
    for (final id in selected) readModule(id, data[id]!),
  ], requires: requirements);

  void refreshScreens() {
    monitors = data.containsKey('wallpaper') ? connectedScreens() : {};
  }

  Future<void> open(int? id) async {
    final b = id == null ? null : await openScheme(library, id);
    final bindings = id == null
        ? <String, String>{}
        : await LocalBindings(library).read(id);
    if (!mounted) return;
    setState(() {
      version = id;
      name.text = b?.name ?? '我的桌面';
      data
        ..clear()
        ..addAll(b?.modules ?? {});
      sources.clear();
      selected
        ..clear()
        ..addAll(data.keys);
      requirements
        ..clear()
        ..addAll(b?.requires ?? {});
      skipped
        ..clear()
        ..addAll(b?.skippedModules ?? {});
      paths
        ..clear()
        ..addAll(bindings);
      refreshScreens();
      dirty = false;
    });
  }

  @override
  Future<void> save() => run(() async {
    final b = bundle();
    final id = await saveScheme(library, b);
    await LocalBindings(
      library,
    ).save(id, {for (final key in bindingSlots(b.modules)) key: ?paths[key]});
    if (!mounted) return;
    setState(() {
      version = id;
      skipped.clear();
      dirty = false;
    });
    notice('已保存「${b.name}」 · #$id');
  });

  Future<Map<String, Object?>?> pick(String kind) async {
    final rows = await library.versions(kind);
    if (!mounted) return null;
    if (rows.isEmpty) {
      notice(
        kind == 'scheme'
            ? '暂无方案，请先保存版本或导入方案包。'
            : '请先在「${kind == "colors" ? "配色" : label(kind)}」中保存版本。',
      );
      return null;
    }
    return showDialog<Map<String, Object?>>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(kind == 'scheme' ? '打开方案版本' : '选择${label(kind)}版本'),
        children: [
          for (final row in rows)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, row),
              child: Text('${row["name"]}  ·  #${row["id"]}'),
            ),
        ],
      ),
    );
  }

  Future<void> choose(String id) => run(() async {
    final row = await pick(id);
    if (row == null) return;
    final value = readModule(
      id,
      await library.loadVersion(row['id'] as int),
    ).export();
    if (!mounted) return;
    setState(() {
      for (final slot in bindingSlots({if (data[id] != null) id: data[id]!})) {
        paths.remove(slot);
      }
      data[id] = value;
      sources[id] = '${row["name"]}  ·  #${row["id"]}';
      skipped.remove(id);
      selected.add(id);
      requirements.remove(id);
      if (id == 'wallpaper') refreshScreens();
      dirty = true;
    });
  });
  Future<void> openSaved() async {
    final row = await pick('scheme');
    if (row != null && mounted && await leave() && mounted) {
      await run(() => open(row['id'] as int));
    }
  }

  Future<void> create() async {
    if (await leave() && mounted) await run(() => open(null));
  }

  Future<void> receive([String? path]) async {
    if (busy) return;
    final input = path ?? (await openFile(acceptedTypeGroups: [_type]))?.path;
    if (input == null || !mounted || !await leave() || !mounted) return;
    await run(() async {
      late int id;
      final b = await importScheme(
        File(input),
        library,
        onSaved: (value) => id = value,
      );
      await open(id);
      notice('已导入「${b.name}」 · 仅保存到本机，未更改系统设置。');
    });
  }

  Future<void> share() => run(() async {
    final b = bundle();
    var bytes = 0;
    for (final id in b.assets) {
      bytes += await library.resolve(id).length();
    }
    if (!mounted) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('导出方案包'),
        scrollable: true,
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '${b.name}  ·  格式 v1  ·  ${b.assets.length} 份资源，共 ${(bytes / 1024).toStringAsFixed(1)} KB',
            ),
            const SizedBox(height: 14),
            for (final id in b.modules.keys)
              Text(
                [
                  '${label(id)} v1  ·  ${_features[id]!.$2}',
                  if (b.requires[id] case final caps? when caps.isNotEmpty)
                    '所需能力 · ${caps.join('、')}',
                ].join('\n'),
              ),
            const SizedBox(height: 14),
            const Text('仅导出已勾选的内容。本机绑定与还原记录不会随包分享。'),
            if (b.modules['ime']?['image'] != null ||
                b.modules.containsKey('wallpaper'))
              const Text(
                '包含图片原图，元数据可能含拍摄时间、位置或作者，请确认后分享。',
                style: TextStyle(color: Color(0xff904621)),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FButton(
            onPress: () => Navigator.pop(ctx, true),
            child: const Text('选择保存位置'),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    final dest = await getSaveLocation(
      suggestedName: '${b.name}.zyscheme',
      acceptedTypeGroups: [_type],
    );
    if (dest == null) return;
    final output = await writeSelectedBundle(b, dest.path, library);
    notice('已导出 ${p.basename(output.path)}');
  });
  void review() {
    try {
      final b = bundle();
      final bindings = {...paths};
      Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => ReviewView(
            coordinator: widget.coordinator,
            bundle: b,
            selected: b.modules.keys.toSet(),
            localHost: () => receivingHost(
              widget.coordinator.host,
              bindings,
              screens: b.modules.containsKey('wallpaper')
                  ? connectedScreens().keys
                  : null,
            ),
          ),
        ),
      );
    } on FormatException catch (e) {
      notice(e.message);
    }
  }

  Future<void> bind(String key) => run(() async {
    String? target;
    if (key.startsWith('screen')) {
      refreshScreens();
      if (monitors.isEmpty) return notice('没有可用的显示器，请连接后重试。');
      target = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text('为${bindingLabel(key)}选择显示器'),
          children: [
            for (final e in monitors.entries)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, e.key),
                child: Text(e.value),
              ),
          ],
        ),
      );
      if (target != null &&
          paths.entries.any((e) => e.key != key && e.value == target)) {
        return notice('这块显示器已绑定，请先解除原绑定。');
      }
    } else {
      target = key.endsWith('folder')
          ? await getDirectoryPath()
          : (await openFile(
              acceptedTypeGroups: [
                const XTypeGroup(label: '快捷方式', extensions: ['lnk']),
              ],
            ))?.path;
      if (target != null && !availablePath(key, target)) {
        return notice('请选择本机普通文件夹或 .lnk 文件。');
      }
    }
    if (target != null && mounted) await setBinding(key, target);
  });

  Future<void> setBinding(String key, String? target) async {
    final next = {...paths}..remove(key);
    if (target != null) next[key] = target;
    if (version != null && !dirty) {
      await LocalBindings(library).save(version!, next);
    }
    if (!mounted) return;
    setState(() {
      paths
        ..clear()
        ..addAll(next);
      if (version == null) dirty = true;
    });
  }

  Widget binding(String key) {
    final value = paths[key];
    final description = value == null
        ? null
        : key.startsWith('screen')
        ? monitors[value]
        : availablePath(key, value)
        ? value
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                bindingLabel(key),
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
            TextButton(
              onPressed: busy ? null : () => bind(key),
              child: Text(value == null ? '绑定' : '更换'),
            ),
            if (value != null)
              IconButton(
                tooltip: '解除绑定',
                icon: const Icon(FLucideIcons.x, size: 16),
                onPressed: busy ? null : () => run(() => setBinding(key, null)),
              ),
          ],
        ),
        Text(
          description ?? (value == null ? '尚未绑定，将跳过' : '目标已失效，请重新绑定'),
          style: const TextStyle(color: slate, fontSize: 12),
        ),
      ],
    );
  }

  Widget module(String id) {
    final chosen = selected.contains(id);
    final config = data[id];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: chosen ? const Color(0xffeaf1f6) : Colors.white60,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(color: chosen ? sky : Colors.black12),
      ),
      child: Row(
        children: [
          Checkbox(
            value: chosen,
            semanticLabel: '包含${label(id)}',
            onChanged: busy
                ? null
                : (v) {
                    if (config == null) {
                      choose(id);
                      return;
                    }
                    setState(() {
                      if (v == true) {
                        selected.add(id);
                      } else {
                        selected.remove(id);
                      }
                      dirty = true;
                    });
                  },
          ),
          Icon(_features[id]!.$1, size: 19, color: slate),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 11),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    [label(id), ?sources[id]].join('  ·  '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if (config != null)
                    Text(
                      moduleSummary(id, config),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, color: slate),
                    ),
                ],
              ),
            ),
          ),
          TextButton(
            key: ValueKey('choose.$id'),
            onPressed: busy ? null : () => choose(id),
            child: Text(config == null ? '选择版本' : '更换版本'),
          ),
          const SizedBox(width: 6),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = included;
    final slots = bindingSlots(active);
    final ready = !busy && selected.isNotEmpty;
    return DropTarget(
      onDragEntered: (_) => setState(() => hover = true),
      onDragExited: (_) => setState(() => hover = false),
      onDragDone: (drop) {
        setState(() => hover = false);
        if (drop.files.length != 1) return notice('请一次拖入一个 .zyscheme 方案包。');
        receive(drop.files.single.path);
      },
      child: Workspace(
        title: '我的方案',
        active: '我的方案',
        onNavigate: navigate,
        settingsTitle: '方案设置',
        actions: [
          Controls.action('新建方案', FLucideIcons.plus, () {
            if (!busy) create();
          }),
          Controls.action('打开方案版本', FLucideIcons.folderOpen, () {
            if (!busy) openSaved();
          }),
        ],
        settings: SettingsPane([
          SettingGroup(
            '方案版本',
            FLucideIcons.layers,
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: name,
                  enabled: !busy,
                  onChanged: (_) => setState(() => dirty = true),
                  decoration: const InputDecoration(
                    labelText: '方案名称',
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  '${version == null ? "新建方案" : "版本 #$version"}${dirty ? " · 未保存" : ""}',
                  style: const TextStyle(color: slate, fontSize: 12),
                ),
                const SizedBox(height: 10),
                FButton(
                  onPress: ready ? save : null,
                  child: const Text('保存版本'),
                ),
                TextButton(
                  onPressed: busy ? null : openSaved,
                  child: const Text('打开已保存版本'),
                ),
              ],
            ),
          ),
          SettingGroup(
            '应用与分享',
            FLucideIcons.share2,
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FButton(
                  onPress: ready ? review : null,
                  child: const Text('预览变更'),
                ),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: ready ? share : null,
                  icon: const Icon(FLucideIcons.download, size: 16),
                  label: const Text('导出方案包'),
                ),
                const SizedBox(height: 6),
                const Text(
                  '保存、导出与预检仅包含勾选项。未选项目保留本机设置。',
                  style: TextStyle(fontSize: 12, color: slate),
                ),
              ],
            ),
          ),
          if (slots.isNotEmpty)
            SettingGroup(
              '本机绑定',
              FLucideIcons.monitor,
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '只记录在本机，换机后请重新绑定。',
                    style: TextStyle(fontSize: 12, color: slate),
                  ),
                  for (final key in slots) binding(key),
                ],
              ),
            ),
        ]),
        child: Material(
          type: MaterialType.transparency,
          child: ListView(
            children: [
              SchemePreview(library: library, modules: active),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: hover ? sky : paper,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '拖入 .zyscheme 方案包',
                        style: TextStyle(color: ink),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: busy ? null : receive,
                      icon: const Icon(FLucideIcons.fileUp, size: 16),
                      label: const Text('导入方案'),
                    ),
                  ],
                ),
              ),
              if (busy) const LinearProgressIndicator(),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 14),
                child: Text(
                  '方案内容   ${selected.length} / 6',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              for (final e in skipped.entries)
                Text('${label(e.key)} v${e.value} 暂不支持，已跳过。'),
              for (final id in _features.keys) module(id),
            ],
          ),
        ),
      ),
    );
  }
}
