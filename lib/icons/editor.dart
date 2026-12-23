import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../apply/coordinator.dart';
import '../apply/journal.dart';
import '../apply/module.dart';
import '../apply/review_view.dart';

import '../library/gallery.dart';
import '../library/resource_preview.dart';
import '../library/store.dart';
import '../packages/format.dart';
import '../shell/controls.dart';
import '../shell/desktop.dart';
import '../shell/dialog.dart';
import '../shell/workspace.dart';
import 'module.dart';

class IconEditor extends StatefulWidget {
  const IconEditor({
    super.key,
    required this.library,
    required this.coordinator,
    required this.onNavigate,
  });
  final Library? library;
  final Coordinator? coordinator;
  final ValueChanged<String> onNavigate;
  @override
  State<IconEditor> createState() => _IconEditorState();
}

class _IconEditorState extends State<IconEditor> with DesktopDraft<IconEditor> {
  final name = TextEditingController(text: '我的图标');
  final targets = <String, String>{};
  final previews = PreviewQueue();
  final selections = PreviewQueue();
  final chosen = <String, Uint8List>{};
  final pending = <String, Object>{};
  late var gallery = widget.library?.importedIcons();
  late final paths = {
    for (final slot in IconModule.targetsByName.keys.where(
      IconModule.needsPath,
    ))
      slot: TextEditingController(
        text: widget.coordinator?.host.bindings[IconModule.targetId(slot)],
      ),
  };
  String slot = 'system';
  int revision = 0;

  @override
  void dispose() {
    name.dispose();
    for (final path in paths.values) {
      path.dispose();
    }
    super.dispose();
  }

  void notice(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  Map<String, Object?> get config => {
    'targets': {...targets},
  };
  void edit() {
    dirty = true;
    revision++;
  }

  // Keep a click tied to its original slot and let a newer click replace it.
  Future<void> choose(String id, int size, Uint8List? image) async {
    final target = slot;
    final token = Object();
    if (image == null) {
      setState(() => pending[target] = token);
      try {
        image = await selections.loadAsset(
          widget.library!,
          id,
          'icon',
          () => mounted && pending[target] == token,
          expectedSize: size,
        );
      } catch (_) {
        if (mounted && pending[target] == token) {
          setState(() => pending.remove(target));
          notice('图标无法解码，请检查资源。');
        }
        return;
      }
      if (!mounted || pending[target] != token || image == null) return;
    }
    final bytes = image;
    setState(() {
      pending.remove(target);
      targets[target] = id;
      chosen[target] = bytes;
      edit();
    });
  }

  Future<void> navigate(String page) async {
    if (await leave() && mounted) widget.onNavigate(page);
  }

  @override
  Future<void> save() async {
    if (pending.isNotEmpty) return notice('正在读取选中的图标，请稍候。');
    final title = name.text.trim();
    if (title.isEmpty) return notice('请填写图标名称');
    if (targets.isEmpty) return notice('请先选择 ICO 图标');
    final saved = revision;
    try {
      await widget.library!.save(
        'icons',
        title,
        config,
        targets.values.toSet(),
      );
      if (!mounted) return;
      if (saved == revision) dirty = false;
      notice('已保存「$title」');
    } catch (_) {
      if (mounted) notice('保存失败，请检查图标资源。');
    }
  }

  Future<void> open() async {
    try {
      final library = widget.library!;
      final rows = await library.versions('icons');
      if (!mounted) return;
      if (rows.isEmpty) return notice('还没有保存的图标版本');
      final row = await DeskDialog.choose<Map<String, Object?>>(
        context,
        '打开图标版本',
        {for (final row in rows) row: '${row["name"]}  ·  #${row["id"]}'},
      );
      if (row == null || !mounted || !await leave()) return;
      final data = IconModule().parse(
        await library.loadVersion(row['id'] as int),
      );
      final next = data['targets'] as Map<String, String>;
      if (!mounted) return;
      setState(() {
        name.text = row['name'] as String;
        pending.clear();
        chosen.clear();
        targets
          ..clear()
          ..addAll(next);
        slot = targets.keys.first;
        for (final path in paths.values) {
          path.clear();
        }
        dirty = false;
        revision++;
      });
    } catch (_) {
      if (mounted) notice('该版本无法打开，请检查图标和配置。');
    }
  }

  void review() {
    final host = widget.coordinator!.host;
    final bindings = {...host.bindings};
    for (final entry in paths.entries) {
      final key = IconModule.targetId(entry.key);
      bindings.remove(key);
      final path = entry.value.text.trim().replaceAll(RegExp(r'^"|"$'), '');
      if (path.isEmpty || !targets.containsKey(entry.key)) continue;
      if (!p.isAbsolute(path) ||
          (entry.key == 'shortcut' &&
              p.extension(path).toLowerCase() != '.lnk')) {
        return notice('请填写完整的本机路径，快捷方式需以 .lnk 结尾。');
      }
      bindings[key] = p.normalize(path);
    }
    // Bindings live only in the receiving host for this preflight and apply.
    final local = Host(
      platform: host.platform,
      library: host.library,
      modules: host.modules,
      capabilities: host.capabilities,
      build: host.build,
      profile: host.profile,
      restrictTarget: host.restrictTarget,
      restrictModule: host.restrictModule,
      bindings: bindings,
    );
    final bundle = Bundle(
      kind: 'scheme',
      name: name.text.trim(),
      modules: {'icons': config},
      assets: targets.values.toSet(),
    );
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ReviewView(
          bundle: bundle,
          coordinator: Coordinator(
            Journal(widget.coordinator!.journal.library, local),
          ),
        ),
      ),
    );
  }

  Widget tile(
    String label,
    String? id,
    bool selected,
    ValueChanged<Uint8List?> onTap, {
    IconData? fallback,
    String? target,
    int? expectedSize,
  }) {
    final colors = Theme.of(context).colorScheme;
    Widget buildTile(Uint8List? image, bool loading) => Semantics(
      selected: selected,
      button: true,
      child: InkWell(
        key: target == null ? null : ValueKey('slot-$target'),
        onTap: () => onTap(image),
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 116,
          height: 114,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: selected
                ? colors.primary.withValues(alpha: .08)
                : colors.surfaceContainerHighest,
            border: Border.all(
              width: 2,
              color: selected ? colors.primary : Colors.transparent,
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              if (pending.containsKey(target))
                const SizedBox.square(
                  dimension: 24,
                  child: Icon(
                    FLucideIcons.image,
                    color: slate,
                    semanticLabel: '正在读取所选图标',
                  ),
                )
              else if (loading)
                const SizedBox.square(
                  dimension: 38,
                  child: Center(child: Icon(FLucideIcons.image, color: slate)),
                )
              else if (image == null)
                Icon(
                  fallback ?? FLucideIcons.imageOff,
                  size: 38,
                  color: colors.primary,
                )
              else
                Image.memory(
                  image,
                  width: 56,
                  height: 56,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => const Icon(FLucideIcons.imageOff),
                ),
              Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
            ],
          ),
        ),
      ),
    );

    if (id == null) return buildTile(null, false);
    if (chosen[target] case final image?) return buildTile(image, false);
    return _IconPreview(
      key: ValueKey((target, id)),
      library: widget.library!,
      id: id,
      queue: previews,
      size: expectedSize,
      builder: buildTile,
    );
  }

  Widget binding(String key, TextEditingController controller) => TextField(
    controller: controller,
    decoration: InputDecoration(
      labelText: key == 'folder' ? '本机文件夹路径' : '本机 .lnk 文件路径',
      hintText: '粘贴完整路径，留空则跳过',
      suffixIcon: key == 'folder'
          ? IconButton(
              tooltip: '选择文件夹',
              icon: const Icon(FLucideIcons.folderOpen),
              onPressed: () async {
                final path = await getDirectoryPath();
                if (mounted && path != null) controller.text = path;
              },
            )
          : null,
    ),
  );

  @override
  Widget build(BuildContext context) => Workspace(
    title: '桌面图标',
    active: '桌面背景',
    settingsTitle: '图标设置',
    onNavigate: navigate,
    settings: SettingsPane([
      SettingGroup(
        '图标版本',
        FLucideIcons.layers,
        Column(
          spacing: Controls.settingsGap,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: name,
              decoration: const InputDecoration(labelText: '图标名称'),
              onChanged: (_) => edit(),
            ),

            FButton(
              onPress: targets.isEmpty || pending.isNotEmpty ? null : save,
              child: const Text('保存图标'),
            ),
            TextButton(
              onPressed: widget.library == null || pending.isNotEmpty
                  ? null
                  : open,
              child: const Text('打开已保存版本'),
            ),
            OutlinedButton(
              onPressed:
                  targets.isEmpty ||
                      widget.coordinator == null ||
                      pending.isNotEmpty
                  ? null
                  : review,
              child: const Text('预览变更'),
            ),
          ],
        ),
      ),
      const SettingGroup(
        '应用条件',
        FLucideIcons.shieldCheck,
        Text('未验证的系统仅供预览。本机路径仅在当前编辑时使用，不随版本保存或分享。未绑定的目标会跳过。'),
      ),
    ]),
    child: DesktopSection(
      active: '图标',
      onNavigate: navigate,
      child: CustomScrollView(
        slivers: [
          SliverList.list(
            children: [
              const Text(
                '选择桌面图标目标',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  for (final e in IconModule.targetsByName.entries)
                    tile(
                      e.value,
                      targets[e.key],
                      slot == e.key,
                      (_) => setState(() => slot = e.key),
                      target: e.key,
                      fallback: targets.containsKey(e.key)
                          ? null
                          : switch (e.key) {
                              'system' => FLucideIcons.monitor,
                              'network' => FLucideIcons.network,
                              'shortcut' => FLucideIcons.arrowUpRight,
                              _ => FLucideIcons.folder,
                            },
                    ),
                ],
              ),
              if (paths[slot] case final controller?) ...[
                const SizedBox(height: 16),
                binding(slot, controller),
              ],
              const SizedBox(height: 20),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '为「${IconModule.targetsByName[slot]}」选择 ICO',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  if (targets.containsKey(slot))
                    TextButton(
                      onPressed: () => setState(() {
                        targets.remove(slot);
                        chosen.remove(slot);
                        pending.remove(slot);
                        edit();
                      }),
                      child: const Text('移除此项'),
                    ),
                  TextButton.icon(
                    onPressed: () async {
                      try {
                        final id = await pickDesktopAsset(widget.library, [
                          'ico',
                        ]);
                        if (!mounted || id == null) return;
                        setState(() {
                          gallery = widget.library?.importedIcons();
                        });
                      } catch (_) {
                        if (mounted) notice('导入失败，请检查文件格式。');
                      }
                    },
                    icon: const Icon(FLucideIcons.plus, size: 16),
                    label: const Text('导入图标'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
            ],
          ),
          GallerySliver(
            rows: gallery,
            empty: '暂无 ICO。导入图标后，可为每个目标分别选择图标。',
            maxWidth: 156,
            height: 114,
            tile: (row) {
              final id = row['id'] as String;
              return tile(
                row['name'] as String,
                id,
                targets[slot] == id,
                (image) => choose(id, row['size'] as int, image),
                expectedSize: row['size'] as int,
              );
            },
          ),
        ],
      ),
    ),
  );
}

class _IconPreview extends StatefulWidget {
  const _IconPreview({
    super.key,
    required this.library,
    required this.queue,
    required this.id,
    required this.size,
    required this.builder,
  });
  final Library library;
  final PreviewQueue queue;
  final String id;
  final int? size;
  final Widget Function(Uint8List?, bool) builder;
  @override
  State<_IconPreview> createState() => _IconPreviewState();
}

class _IconPreviewState extends State<_IconPreview> {
  late final preview = widget.queue.loadAsset(
    widget.library,
    widget.id,
    'icon',
    () => mounted,
    expectedSize: widget.size,
  );
  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: preview,
    builder: (_, snapshot) => widget.builder(
      snapshot.data,
      snapshot.connectionState != ConnectionState.done,
    ),
  );
}
