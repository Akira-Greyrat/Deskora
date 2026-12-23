import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../apply/coordinator.dart';
import '../apply/review_view.dart';
import '../library/catalog.dart';
import '../library/gallery.dart';
import '../library/store.dart';
import '../packages/format.dart';
import '../shell/controls.dart';
import '../shell/desktop.dart';
import '../shell/dialog.dart';
import '../shell/resource_actions.dart';
import '../shell/workspace.dart';
import 'module.dart';

class WallpaperEditor extends StatefulWidget {
  const WallpaperEditor({
    super.key,
    required this.library,
    required this.coordinator,
    required this.onNavigate,
  });
  final Library? library;
  final Coordinator? coordinator;
  final ValueChanged<String> onNavigate;
  @override
  State<WallpaperEditor> createState() => _WallpaperEditorState();
}

class _WallpaperEditorState extends State<WallpaperEditor>
    with DesktopDraft<WallpaperEditor> {
  final name = TextEditingController(text: '我的壁纸');
  final images = <String, String>{};
  String fit = 'fill';
  int _revision = 0;
  int screens = 1, selected = 1;

  String get slot => 'screen$selected';
  Map<String, Object?> get config => {
    'images': {...images},
    'fit': fit,
  };
  bool get ready => images.length == screens;
  void _edit() {
    dirty = true;
    _revision++;
  }

  late var gallery = widget.library == null ? null : _wallpapers();
  Future<List<Map<String, Object?>>> _wallpapers() async {
    final library = widget.library!;
    final items = await library.catalog(kind: 'image');
    final hidden = library.hiddenWallpapers;
    return items.where((row) => !hidden.contains(row['id'])).toList();
  }

  bool removing = false;
  Future<void> _remove(String id, String title) async {
    if (removing) return;
    removing = true;
    try {
      final selected = images.containsValue(id);
      if (!await confirmRemoval(
            context,
            '壁纸',
            title,
            '${selected ? "将清除当前编辑中使用这张图片的屏幕选图。" : ""}'
                '保留原始文件和已保存的方案、皮肤或套件正在使用的图片。',
          ) ||
          !mounted) {
        return;
      }
      final deleted = await widget.library!.removeWallpaper(id);
      if (!mounted) return;
      setState(() {
        gallery = _wallpapers();
        if (images.containsValue(id)) {
          images.removeWhere((_, value) => value == id);
          _revision++;
          dirty = images.isNotEmpty;
        }
      });
      notice(deleted ? '已删除壁纸「$title」' : '已从壁纸列表移除，其他内容仍在使用这张图片。');
    } catch (_) {
      if (mounted) notice('删除失败，请检查本地资源和文件占用情况。');
    } finally {
      removing = false;
    }
  }

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  void notice(String message) =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
  Future<void> navigate(String page) async {
    if (page != '桌面背景' && await leave() && mounted) widget.onNavigate(page);
  }

  @override
  Future<void> save() async {
    if (!ready) return notice('请为每块屏幕选择图片');
    final title = name.text.trim();
    final revision = _revision;
    final savedConfig = config;
    final savedRefs = images.values.toSet();
    if (title.isEmpty) return notice('请填写壁纸名称');
    try {
      await widget.library!.save('wallpaper', title, savedConfig, savedRefs);
      if (mounted) {
        if (_revision == revision) dirty = false;
        notice('已保存「$title」');
      }
    } catch (_) {
      if (mounted) notice('保存失败，请检查图片资源。');
    }
  }

  Future<void> open() async {
    try {
      final rows = await widget.library!.versions('wallpaper');
      if (!mounted) return;
      if (rows.isEmpty) return notice('还没有保存的壁纸版本');
      final row = await DeskDialog.choose<Map<String, Object?>>(
        context,
        '打开壁纸版本',
        {for (final row in rows) row: '${row["name"]}  ·  #${row["id"]}'},
      );
      if (row == null || !mounted || !await leave()) return;
      final data = WallpaperModule().parse(
        await widget.library!.loadVersion(row['id'] as int),
      );
      final next = data['images'] as Map<String, String>;
      if (!mounted) return;
      setState(() {
        images
          ..clear()
          ..addAll(next);
        name.text = row['name'] as String;
        fit = data['fit'] as String;
        selected = 1;
        screens = images.keys
            .map((s) => int.parse(s.substring(6)))
            .reduce((a, b) => a > b ? a : b);
        dirty = false;
      });
    } catch (_) {
      if (mounted) notice('该版本无法打开，请检查图片和配置。');
    }
  }

  void review() {
    final bundle = Bundle(
      kind: 'scheme',
      name: name.text.trim(),
      modules: {'wallpaper': config},
      assets: images.values.toSet(),
    );
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            ReviewView(bundle: bundle, coordinator: widget.coordinator!),
      ),
    );
  }

  Widget image(String id, {bool thumb = false}) {
    const error = Center(child: Icon(FLucideIcons.imageOff));
    try {
      return Image.file(
        widget.library!.resolve(id),
        cacheWidth: thumb ? 220 : 1200,
        fit: thumb
            ? BoxFit.cover
            : switch (fit) {
                'fit' => BoxFit.contain,
                'stretch' => BoxFit.fill,
                _ => BoxFit.cover,
              },
        errorBuilder: (_, _, _) => error,
      );
    } catch (_) {
      return error;
    }
  }

  Widget screen(int i) {
    final id = images['screen$i'];
    return Semantics(
      selected: i == selected,
      label: '选择屏幕 $i',
      button: true,
      child: InkWell(
        onTap: () => setState(() => selected = i),
        child: Column(
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Container(
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: id == null
                      ? Theme.of(context).colorScheme.surfaceContainerHighest
                      : ink,
                  border: Border.all(
                    width: 4,
                    color: i == selected ? ocean : Colors.white70,
                  ),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: id == null
                    ? Center(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                FLucideIcons.image,
                                size: 32,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                              const SizedBox(height: 10),
                              const Text('请从下方选择或导入壁纸'),
                            ],
                          ),
                        ),
                      )
                    : image(id),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '屏幕 $i${i == selected ? "  ·  编辑中" : ""}',
              style: TextStyle(
                color: Theme.of(context).colorScheme.primary,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Workspace(
    title: '桌面背景',
    active: '桌面背景',
    settingsTitle: '壁纸设置',
    onNavigate: navigate,
    settings: SettingsPane([
      SettingGroup(
        '屏幕与布局',
        FLucideIcons.monitor,
        Column(
          spacing: Controls.settingsGap,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Controls.select(
              {
                for (int i = 1; i <= (screens > 4 ? screens : 4); i++)
                  '$i 块屏幕': i,
              },
              screens,
              (n) => setState(() {
                screens = n;
                if (selected > n) selected = n;
                images.removeWhere((k, _) => int.parse(k.substring(6)) > n);
                _edit();
              }),
            ),

            Controls.select(
              const {'填充': 'fill', '适应': 'fit', '拉伸': 'stretch'},
              fit,
              (v) => setState(() {
                fit = v;
                _edit();
              }),
            ),

            const Text('所有屏幕共用适配方式。预览采用 16∶9 逻辑屏幕，换机后需重新绑定。'),
          ],
        ),
      ),
      SettingGroup(
        '壁纸版本',
        FLucideIcons.layers,
        Column(
          spacing: Controls.settingsGap,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: name,
              decoration: const InputDecoration(labelText: '壁纸名称'),
              onChanged: (_) => _edit(),
            ),

            FButton(onPress: ready ? save : null, child: const Text('保存壁纸')),
            TextButton(
              onPressed: widget.library == null ? null : open,
              child: const Text('打开已保存版本'),
            ),
            OutlinedButton(
              onPressed: ready && widget.coordinator != null ? review : null,
              child: const Text('预览变更'),
            ),
          ],
        ),
      ),
      const SettingGroup(
        '应用条件',
        FLucideIcons.info,
        Text('未验证环境仅供预览。聚焦、幻灯片或屏幕缺失时不会自动写入。'),
      ),
    ]),
    child: DesktopSection(
      active: '壁纸',
      onNavigate: navigate,
      child: CustomScrollView(
        slivers: [
          SliverList.list(
            children: [
              LayoutBuilder(
                builder: (_, box) {
                  final columns = screens == 1 || box.maxWidth < 420 ? 1 : 2;
                  return Wrap(
                    spacing: 16,
                    runSpacing: 12,
                    alignment: WrapAlignment.center,
                    children: [
                      for (int i = 1; i <= screens; i++)
                        SizedBox(
                          width: ((box.maxWidth - 16 * (columns - 1)) / columns)
                              .clamp(0, 640),
                          child: screen(i),
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 24),
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    '为屏幕 $selected 选择图片',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () async {
                      try {
                        final id = await pickDesktopAsset(widget.library, [
                          'jpg',
                          'jpeg',
                          'png',
                        ]);
                        if (!mounted || id == null) return;
                        widget.library!.showWallpaper(id);
                        setState(() {
                          gallery = _wallpapers();
                          images[slot] = id;
                          _edit();
                        });
                      } catch (_) {
                        if (mounted) notice('导入失败，请检查文件格式。');
                      }
                    },
                    icon: const Icon(FLucideIcons.plus, size: 16),
                    label: const Text('导入图片'),
                  ),
                ],
              ),
            ],
          ),
          GallerySliver(
            rows: gallery,
            empty: '图库暂无图片。导入 JPG 或 PNG 后，在这里为每块屏幕选图。',
            maxWidth: 192,
            height: 116,
            tile: (item) => Semantics(
              selected: item['id'] == images[slot],
              button: true,
              child: InkWell(
                onTap: () => setState(() {
                  images[slot] = item['id'] as String;
                  _edit();
                }),
                child: SizedBox(
                  width: double.infinity,
                  child: Column(
                    children: [
                      Container(
                        width: double.infinity,
                        height: 80,
                        clipBehavior: Clip.antiAlias,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            width: 3,
                            color: item['id'] == images[slot]
                                ? ocean
                                : Colors.white54,
                          ),
                        ),
                        child: image(item['id'] as String, thumb: true),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              item['name'] as String,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          resourceAction(
                            '打开文件所在位置',
                            FLucideIcons.folderOpen,
                            () => revealResources(context, widget.library!, [
                              item['id'] as String,
                            ]),
                          ),
                          resourceAction(
                            '删除壁纸',
                            FLucideIcons.trash2,
                            () => _remove(
                              item['id'] as String,
                              item['name'] as String,
                            ),
                            destructive: true,
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
