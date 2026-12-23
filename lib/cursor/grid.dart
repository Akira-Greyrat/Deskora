import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../apply/coordinator.dart';
import '../apply/planner.dart';
import '../library/catalog.dart';
import '../library/store.dart';
import '../packages/format.dart';
import '../shell/controls.dart';
import '../shell/desktop.dart';
import '../shell/dialog.dart';
import '../shell/preferences.dart';
import '../shell/resource_actions.dart';
import '../shell/window.dart';
import '../shell/workspace.dart';
import 'cursor_module.dart';
import 'decode.dart';
import 'roles.dart';
import 'sets.dart';
import 'shelf.dart';

export 'sets.dart';

const _placeholders = {
  'Help': FLucideIcons.circleQuestionMark,
  'AppStarting': FLucideIcons.loaderCircle,
  'Wait': FLucideIcons.hourglass,
  'Crosshair': FLucideIcons.crosshair,
  'IBeam': FLucideIcons.textCursor,
  'NWPen': FLucideIcons.penTool,
  'No': FLucideIcons.ban,
  'SizeNS': FLucideIcons.moveVertical,
  'SizeWE': FLucideIcons.moveHorizontal,
  'SizeNWSE': FLucideIcons.moveDiagonal2,
  'SizeNESW': FLucideIcons.moveDiagonal,
  'SizeAll': FLucideIcons.move,
  'UpArrow': FLucideIcons.arrowUp,
  'Hand': FLucideIcons.hand,
  'Pin': FLucideIcons.mapPin,
  'Person': FLucideIcons.userRound,
};
const _files = {'cur', 'ani', 'inf', 'zip'};

class CursorEditor extends StatefulWidget {
  const CursorEditor({
    super.key,
    required this.library,
    required this.onNavigate,
    this.canNavigateAway,
    this.initial,
    this.coordinator,
  });

  final Library? library;
  final ValueChanged<String> onNavigate;
  final bool Function(String)? canNavigateAway;
  final CursorSet? initial;
  final Coordinator? coordinator;

  @override
  State<CursorEditor> createState() => _CursorEditorState();
}

class _CursorEditorState extends State<CursorEditor>
    with DesktopDraft<CursorEditor> {
  late final name = TextEditingController(
    text: widget.initial?.name ?? '新建指针方案',
  );
  late var assets = {...?widget.initial?.assets};
  late var roles = {...?widget.initial?.roles};
  late var conflicts = {...?widget.initial?.conflicts};
  var busy = false;
  var paused = false;
  var hotspots = false;
  late bool details = widget.initial != null;
  late String? cover = widget.initial?.cover;
  late int? size = widget.initial?.size;
  int? mode;
  bool byName = false;
  (int, bool, bool, bool)? defaults;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final prefs = PreferenceScope.of(context);
    if (prefs == null) return;
    final next = (
      prefs.get(Preference.layout),
      prefs.get(Preference.sort),
      prefs.get(Preference.pause),
      prefs.get(Preference.hotspots),
    );
    final previous = defaults;
    if (previous != null && previous.$1 != next.$1) {
      mode = null;
    }
    if (previous?.$2 != next.$2) byName = next.$2;
    if (previous?.$3 != next.$3) paused = next.$3;
    if (previous?.$4 != next.$4) hotspots = next.$4;
    defaults = next;
  }

  final search = TextEditingController();
  String query = '';
  late Future<List<SuiteInfo>> rows = _list();
  Future<List<SuiteInfo>> _list() async =>
      widget.library == null ? [] : SuiteInfo.list(widget.library!);
  CursorSet get current => CursorSet(
    name.text.trim(),
    assets,
    roles,
    conflicts,
    cover: cover,
    size: size,
  );
  bool get ready =>
      widget.library != null && roles.isNotEmpty && conflicts.isEmpty && !busy;
  String? get lastChange {
    final c = widget.coordinator;
    if (c == null) return null;
    for (final id in c.history) {
      final steps = c.journal.library.journalRead(id).steps;
      if (steps.length == 1 &&
          steps.single['target'] == CursorModule.targetId &&
          steps.single['state'] != 'restored') {
        return id;
      }
    }
    return null;
  }

  String? status;

  @override
  void initState() {
    super.initState();
    dirty = widget.initial != null;
  }

  @override
  void dispose() {
    search.dispose();
    name.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (busy) return;
    setState(() {
      busy = true;
      status = null;
    });
    try {
      await operation();
    } on FormatException catch (error) {
      if (mounted) setState(() => status = error.message);
    } on LibraryImportException {
      if (mounted) setState(() => status = '无法导入指针资源，请检查文件格式。');
    } catch (_) {
      if (mounted) setState(() => status = '操作失败，请检查文件及本地存储。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Future<bool> leave() async => !busy && await super.leave();

  Future<void> _replace(Future<void> Function() action) async {
    // Saving from the prompt needs its own _run before the replacement starts.
    if (await leave() && mounted) await _run(action);
  }

  void _load(CursorSet draft, {required bool changed}) {
    if (!mounted) return;
    setState(() {
      details = true;
      name.text = draft.name;
      size = draft.size;
      cover = draft.cover;
      if (cover != null) {
        try {
          widget.library!.resolve(cover!);
        } on FileSystemException {
          cover = null;
        } on ArgumentError {
          cover = null;
        }
      }
      assets = {...draft.assets};
      roles = {...draft.roles};
      conflicts = {...draft.conflicts};
      dirty = changed;
    });
  }

  Future<void> _pick({required bool folder}) => _replace(() async {
    final path = folder
        ? await getDirectoryPath()
        : (await openFile(
            acceptedTypeGroups: [
              XTypeGroup(label: '鼠标指针和 ZIP', extensions: _files.toList()),
            ],
          ))?.path;
    if (path == null) return;
    await _import(path);
  });

  Future<void> _import(String path) async {
    final draft = await importCursorSet(widget.library!, path);
    final valid = draft.roles.isNotEmpty && draft.conflicts.isEmpty;
    if (valid) {
      await draft.save(widget.library!);
      rows = _list();
    }
    _load(draft, changed: !valid);
    if (mounted) setState(() => status = valid ? '套件已导入' : '请点击下方状态，分配未识别的指针。');
  }

  Future<void> _back() async {
    if (await leave() && mounted) {
      setState(() {
        details = false;
        dirty = false;
        status = null;
        assets.clear();
        roles.clear();
        conflicts.clear();
      });
    }
  }

  void _view(SuiteInfo info) => _run(() async {
    _load(
      await openCursorSet(widget.library!, info.id, info.name),
      changed: false,
    );
  });

  void _remove(SuiteInfo info) => _run(() async {
    if (!await confirmRemoval(
          context,
          '套件',
          info.name,
          '保留原始文件、已保存的方案和还原所需的资源。当前系统指针不会改变。',
        ) ||
        !mounted) {
      return;
    }
    await widget.library!.removeCursorSuite(info.id, info.schemeCopies);
    if (!mounted) return;
    setState(() {
      rows = _list();
      status = '已删除套件「${info.name}」';
    });
  });

  Future<void> _open() => _replace(() async {
    final library = widget.library!;
    final rows = await SuiteInfo.list(library);
    if (!mounted) return;
    final selected = await DeskDialog.choose<String>(context, '打开已保存的指针方案', {
      for (final row in rows) '${row.id}': row.name,
    }, empty: '还没有已保存的指针方案。');
    if (selected == null) return;
    final id = int.parse(selected);
    final title = rows.firstWhere((row) => row.id == id).name;
    _load(await openCursorSet(library, id, title), changed: false);
  });

  Future<void> _assign(String role) => _run(() async {
    final library = widget.library!;
    final records = await library.catalog(kind: 'cursor');
    if (!mounted) return;
    final names = {
      for (final entry in assets.entries)
        entry.key: p.basename(entry.value.name),
      for (final row in records)
        if (!assets.containsKey(row['id']))
          row['id']! as String: p.basename(row['name']! as String),
    };
    var choice = await showDeskDialog<String>(
      context: context,
      builder: (ctx) => _PointerPicker(
        title: '更换指针 · ${cursorRoles[role]}',
        library: library,
        assets: assets,
        names: names,
        current: roles[role],
      ),
    );
    String? picked;
    if (choice == '+' && mounted) {
      final file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(label: '指针', extensions: ['cur', 'ani']),
        ],
      );
      if (file == null) return;
      final set = await importCursorSet(library, file.path);
      picked = file.name;
      choice = set.assets.keys.single;
    }
    final id = choice;
    if (id == null || !mounted) return;
    CursorAsset? added;
    if (id.isNotEmpty && !assets.containsKey(id)) {
      final frames = await decodeCursorPreview(
        await readLimited(library.resolve(id), maxResourceBytes),
      );
      final title =
          picked ??
          records.firstWhere((row) => row['id'] == id)['name']! as String;
      added = CursorAsset(title, frames);
      final retained = assets.values.fold(
        0,
        (sum, asset) => sum + previewLength(asset),
      );
      if (retained + previewLength(added) > maxPreviewBytes) {
        throw const FormatException('预览图像总量超限');
      }
    }
    if (!mounted) return;
    setState(() {
      if (added != null) assets[id] = added;
      if (id.isEmpty) {
        roles.remove(role);
      } else {
        roles[role] = id;
      }
      cover = null;
      conflicts.remove(role);
      dirty = true;
    });
  });

  @override
  Future<void> save() => _run(() async {
    final title = name.text.trim();
    if (conflicts.isNotEmpty) throw const FormatException('请先确认有冲突的指针角色');
    if (roles.isEmpty) throw const FormatException('请至少分配一个指针角色');
    if (title.isEmpty) throw const FormatException('请输入指针方案名称');
    await current.save(widget.library!);
    rows = _list();
    if (!mounted) return;
    setState(() {
      dirty = false;
      status = '指针方案已保存。';
    });
  });

  Future<void> _export([SuiteInfo? info]) => _run(() async {
    final data = info == null
        ? current
        : CursorSet(
            info.name,
            {},
            info.roles,
            {},
            size: info.size,
            cover: info.cover,
          );
    final safe = data.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final location = await getSaveLocation(
      suggestedName: '${safe.isEmpty ? "指针套件" : safe}.zip',
      acceptedTypeGroups: [
        const XTypeGroup(label: 'ZIP', extensions: ['zip']),
      ],
    );
    if (location == null) return;
    final ext = p.extension(location.path).toLowerCase();
    await exportCursorSet(
      widget.library!,
      data,
      File(ext == '.zip' ? location.path : '${location.path}.zip'),
      overwrite: ext == '.zip',
    );
    if (mounted) setState(() => status = '已导出「${data.name}」');
  });

  Future<void> _apply() => _run(() async {
    final c = widget.coordinator!;
    final plan = prepare(
      Bundle(
        kind: 'scheme',
        name: current.name.isEmpty ? '指针套件' : current.name,
        modules: {
          'cursor': {
            'roles': Map<String, String>.of(roles),
            if (size != null) 'size': size,
          },
        },
        assets: roles.values.toSet(),
      ),
      {'cursor'},
      c.host,
    );
    if (!plan.canApply || plan.manual.isNotEmpty) {
      throw const FormatException('指针文件无效或当前系统不支持，未修改设置。');
    }
    final result = await c.apply(plan);
    if (mounted) {
      setState(
        () => status = switch (result.status) {
          'verified' => '已套用到 Windows，原设置已备份。',
          'rolledBack' => '套用失败，已恢复原设置。',
          'busy' => '另一个设置任务正在运行，请稍后重试。',
          _ => '套用未完成，请检查系统权限和指针文件。',
        },
      );
    }
  });

  Future<void> _restore(String id) => _run(() async {
    final result = await widget.coordinator!.revert(id, {'cursor'});
    if (mounted) {
      setState(
        () => status = result.status == 'restored'
            ? '已还原上次指针设置。'
            : result.conflicts.isNotEmpty
            ? '指针设置已在其他地方更改，已保留当前设置。'
            : '暂时无法还原，请检查权限和备份文件。',
      );
    }
  });

  Future<void> _navigate(String label) async {
    if (busy) return;
    if (label == '鼠标指针') {
      if (details) await _back();
      return;
    }
    if (widget.canNavigateAway?.call(label) != false && !await leave()) return;
    if (mounted) widget.onNavigate(label);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.library != null && !busy;
    final prefs = DesktopWindow.choicesOf(context);
    final layout = mode ?? prefs?.cursorLayout ?? defaults?.$1 ?? 2;
    final last = lastChange;
    final compact =
        MediaQuery.sizeOf(context).width < 1120 ||
        MediaQuery.textScalerOf(context).scale(14) > 18;
    Widget action(
      String label,
      IconData icon,
      VoidCallback? onTap, {
      bool primary = false,
    }) {
      if (compact) {
        return Controls.tip(
          label,
          IconButton(
            onPressed: onTap,
            icon: Icon(icon, semanticLabel: label, size: 19),
          ),
        );
      }
      final glyph = Icon(icon, size: 16);
      return Padding(
        padding: const EdgeInsets.only(right: 6),
        child: primary
            ? FilledButton.icon(
                onPressed: onTap,
                icon: glyph,
                label: Text(label),
              )
            : TextButton.icon(
                onPressed: onTap,
                icon: glyph,
                label: Text(label),
              ),
      );
    }

    return Workspace(
      active: '鼠标指针',
      title: details ? '套件详情' : '鼠标指针',
      onNavigate: _navigate,
      settingsTitle: details ? '指针设置' : '套件管理',
      actions: details
          ? [
              action('返回套件', FLucideIcons.arrowLeft, busy ? null : _back),
              action('保存副本', FLucideIcons.save, ready && dirty ? save : null),
              action(
                '导出',
                FLucideIcons.download,
                ready ? () => _export() : null,
              ),
              if (widget.coordinator != null)
                action(
                  '一键套用',
                  FLucideIcons.check,
                  ready ? _apply : null,
                  primary: true,
                ),
            ]
          : [
              action(
                '导入文件夹',
                FLucideIcons.folderOpen,
                enabled ? () => _pick(folder: true) : null,
              ),
              action(
                '导入文件 / ZIP',
                FLucideIcons.upload,
                enabled ? () => _pick(folder: false) : null,
                primary: true,
              ),
            ],
      settings: SettingsPane([
        if (details) ...[
          SettingGroup(
            '指针大小',
            FLucideIcons.mousePointer2,
            Column(
              spacing: Controls.settingsGap,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: SizedBox(
                    height: 138,
                    child: Center(
                      child:
                          assets[roles['Arrow'] ?? roles.values.firstOrNull] !=
                              null
                          ? Image.memory(
                              assets[roles['Arrow'] ?? roles.values.first]!
                                  .frames
                                  .first
                                  .png,
                              width: (size ?? 32).toDouble(),
                              height: (size ?? 32).toDouble(),
                            )
                          : const Icon(
                              FLucideIcons.mousePointer2,
                              size: 32,
                              color: ocean,
                            ),
                    ),
                  ),
                ),
                Controls.select<int>(
                  {'保持系统大小': 0, for (final s in cursorSizes) '$s px': s},
                  size ?? 0,
                  (v) {
                    if (!busy) {
                      setState(() {
                        size = v == 0 ? null : v;
                        dirty = true;
                        status = null;
                      });
                    }
                  },
                ),

                const Text(
                  '套用时会先备份当前设置。未分配的状态沿用系统指针。',
                  style: TextStyle(fontSize: 13),
                ),
              ],
            ),
          ),
          SettingGroup(
            '预览选项',
            FLucideIcons.crosshair,
            Column(
              spacing: Controls.settingsGap,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Controls.toggle(
                  '暂停动画',
                  paused,
                  (value) => setState(() => paused = value),
                ),

                Controls.toggle(
                  '显示热点',
                  hotspots,
                  (value) => setState(() => hotspots = value),
                ),
              ],
            ),
          ),
          SettingGroup(
            '套件信息',
            FLucideIcons.pencil,
            Column(
              spacing: Controls.settingsGap,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FTextField(
                  label: const Text('套件名称'),
                  control: .managed(
                    controller: name,
                    onChange: (_) {
                      if (!busy) setState(() => dirty = true);
                    },
                  ),
                  enabled: enabled,
                ),
                TextButton(
                  onPressed: enabled ? _open : null,
                  child: const Text('打开已保存'),
                ),
              ],
            ),
          ),
        ] else ...[
          SettingGroup(
            '浏览套件',
            FLucideIcons.layoutGrid,
            Column(
              spacing: Controls.settingsGap,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                FTextField(
                  hint: '搜索套件名称',
                  control: .managed(
                    controller: search,
                    onChange: (value) =>
                        setState(() => query = value.text.trim().toLowerCase()),
                  ),
                ),

                Controls.select<bool>(
                  {'最新导入': false, '名称排序': true},
                  byName,
                  (value) => setState(() => byName = value),
                ),
              ],
            ),
          ),
          const SettingGroup(
            '支持格式',
            FLucideIcons.folderOpen,
            Text(
              '拖入单套文件夹、ZIP、INF、CUR 或 ANI。优先选用带“预览”或“封面”字样的图片。',
              style: TextStyle(height: 1.65),
            ),
          ),
          SettingGroup(
            '自定义',
            FLucideIcons.slidersHorizontal,
            Column(
              spacing: Controls.settingsGap,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextButton.icon(
                  onPressed: enabled
                      ? () => _load(
                          const CursorSet('新建指针套件', {}, {}, {}),
                          changed: false,
                        )
                      : null,
                  icon: const Icon(FLucideIcons.plus, size: 16),
                  label: const Text('新建套件'),
                ),
                const Text(
                  '可从已导入的指针中逐项搭配，另存为新套件。',
                  style: TextStyle(height: 1.5),
                ),
              ],
            ),
          ),
        ],
        if (last != null)
          SettingGroup(
            '系统指针',
            FLucideIcons.rotateCcw,
            OutlinedButton.icon(
              onPressed: enabled ? () => _restore(last) : null,
              icon: const Icon(FLucideIcons.undo2, size: 16),
              label: const Text('还原上次设置'),
            ),
          ),
      ]),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.library == null || status != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                widget.library == null ? '无法打开本地存储。' : status!,
                style: TextStyle(color: Theme.of(context).colorScheme.primary),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          Expanded(
            child: details
                ? _details(enabled)
                : DropTarget(
                    onDragDone: (event) {
                      if (!enabled) return;
                      if (event.files.length != 1) {
                        setState(() => status = '请每次拖入一套指针。');
                        return;
                      }
                      _run(() => _import(event.files.single.path));
                    },
                    child: FutureBuilder<List<SuiteInfo>>(
                      future: rows,
                      builder: (_, snapshot) {
                        if (snapshot.hasError) {
                          return const Center(child: Text('无法读取已保存的套件。'));
                        }
                        final data = (snapshot.data ?? <SuiteInfo>[])
                            .where(
                              (item) => item.name.toLowerCase().contains(query),
                            )
                            .toList();
                        if (byName) {
                          data.sort((a, b) => a.name.compareTo(b.name));
                        }
                        return Column(
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '我的套件   ${data.length}',
                                    style: const TextStyle(
                                      fontSize: 16,

                                      fontWeight: FontWeight.bold,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                LayoutSwitch(
                                  layout,
                                  (i) => setState(() {
                                    mode = i;
                                    prefs?.cursorLayout = i;
                                  }),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            Expanded(
                              child: widget.library == null
                                  ? const SizedBox.shrink()
                                  : IgnorePointer(
                                      ignoring: busy,
                                      child: query.isNotEmpty && data.isEmpty
                                          ? const Center(child: Text('没有匹配的套件'))
                                          : SuiteShelf(
                                              library: widget.library!,
                                              rows: data,
                                              mode: layout,
                                              open: _view,
                                              export: _export,
                                              remove: _remove,
                                              pickFolder: () =>
                                                  _pick(folder: true),
                                            ),
                                    ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _details(bool enabled) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Expanded(
            child: Text(
              name.text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
            ),
          ),
          Text(
            '${roles.length} / 17',
            style: TextStyle(
              color: Theme.of(context).colorScheme.primary,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
      const SizedBox(height: 12),
      Expanded(
        child: LayoutBuilder(
          builder: (_, b) {
            final cols = ((b.maxWidth + 10) / 115).floor().clamp(2, 6);
            final h = ((b.maxHeight - 20) / 3).clamp(136.0, 218.0);
            return GridView.count(
              crossAxisCount: cols,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: (b.maxWidth - (cols - 1) * 10) / cols / h,
              children: [
                for (final entry in cursorRoles.entries)
                  _roleCard(
                    entry.key,
                    entry.value,
                    assets[roles[entry.key]],
                    conflicts.contains(entry.key),
                    enabled ? () => _assign(entry.key) : null,
                  ),
                Material(
                  color: const Color(0xffe6eef6),
                  borderRadius: BorderRadius.circular(8),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: enabled
                        ? () => _run(() async {
                            final id = await pickDesktopAsset(widget.library, [
                              'png',
                              'jpg',
                              'jpeg',
                            ]);
                            if (mounted && id != null) {
                              setState(() {
                                cover = id;
                                dirty = true;
                                status = null;
                              });
                            }
                          })
                        : null,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        if (cover != null)
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.all(8),
                              child: Image.file(
                                widget.library!.resolve(cover!),
                                cacheWidth: 320,
                                errorBuilder: (_, _, _) =>
                                    const Icon(FLucideIcons.imageOff),
                              ),
                            ),
                          )
                        else
                          const Icon(FLucideIcons.imagePlus, color: slate),
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 9),
                          child: Text(
                            cover == null ? '添加封面' : '更换封面',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: ocean,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    ],
  );

  Widget _roleCard(
    String role,
    String label,
    CursorAsset? asset,
    bool conflict,
    VoidCallback? choose,
  ) {
    final main = role == 'Arrow';
    return Material(
      color: main
          ? Theme.of(context).colorScheme.primary.withValues(alpha: .1)
          : Theme.of(context).colorScheme.surfaceContainerHighest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(
          color: conflict
              ? Colors.orange
              : main
              ? sky
              : Theme.of(context).colorScheme.outlineVariant,
          width: main ? 1.6 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: choose,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Column(
            children: [
              Expanded(
                child: Center(
                  child: asset == null
                      ? Icon(
                          _placeholders[role] ?? FLucideIcons.mousePointer2,
                          color: slate,
                        )
                      : FittedBox(
                          fit: BoxFit.contain,
                          child: _FramePreview(
                            key: ObjectKey(asset),
                            frames: asset.frames,
                            paused: paused,
                            hotspots: hotspots,
                          ),
                        ),
                ),
              ),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              Text(
                asset == null
                    ? (conflict ? '待确认' : '未分配')
                    : p.basename(asset.name),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _FramePreview extends StatefulWidget {
  const _FramePreview({
    super.key,
    required this.frames,
    required this.paused,
    required this.hotspots,
  });

  final List<CursorFrame> frames;
  final bool paused, hotspots;

  @override
  State<_FramePreview> createState() => _FramePreviewState();
}

class _FramePreviewState extends State<_FramePreview> {
  int index = 0;
  Timer? timer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _schedule();
  }

  @override
  void didUpdateWidget(_FramePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.paused != widget.paused) _schedule();
  }

  void _schedule() {
    timer?.cancel();
    if (!TickerMode.valuesOf(context).enabled ||
        ModalRoute.isCurrentOf(context) == false ||
        widget.paused ||
        widget.frames.length < 2) {
      return;
    }
    timer = Timer(Duration(milliseconds: widget.frames[index].ms), () {
      setState(() => index = (index + 1) % widget.frames.length);
      _schedule();
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final frame = widget.frames[index];
    final scale =
        128 / (frame.width > frame.height ? frame.width : frame.height);
    return Column(
      children: [
        SizedBox.square(
          dimension: 128,
          child: Center(
            child: SizedBox(
              width: frame.width * scale,
              height: frame.height * scale,
              child: Stack(
                clipBehavior: Clip.none,
                fit: StackFit.expand,
                children: [
                  Image.memory(
                    frame.png,
                    gaplessPlayback: true,
                    filterQuality: FilterQuality.medium,
                  ),
                  if (widget.hotspots)
                    Positioned(
                      left: (frame.x + 0.5) * scale - 8,
                      top: (frame.y + 0.5) * scale - 8,
                      child: const Icon(
                        FLucideIcons.crosshair,
                        size: 16,
                        color: Color(0xffb9422b),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        if (widget.hotspots)
          Text(
            '热点 (${frame.x}, ${frame.y})',
            style: const TextStyle(fontSize: 11, color: ocean),
          ),
      ],
    );
  }
}

class _PointerPicker extends StatefulWidget {
  const _PointerPicker({
    required this.title,
    required this.library,
    required this.assets,
    required this.names,
    required this.current,
  });
  final String title;
  final Library library;
  final Map<String, CursorAsset> assets;
  final Map<String, String> names;
  final String? current;
  @override
  State<_PointerPicker> createState() => _PointerPickerState();
}

class _PointerPickerState extends State<_PointerPicker> {
  final search = TextEditingController();
  String query = '';
  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.names.entries
        .where((e) => e.value.toLowerCase().contains(query))
        .toList();
    return DeskDialog(
      title: Text(widget.title),
      width: 510,
      scroll: false,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FTextField(
            hint: '搜索指针文件',
            control: .managed(
              controller: search,
              onChange: (v) =>
                  setState(() => query = v.text.trim().toLowerCase()),
            ),
          ),
          const SizedBox(height: 10),
          Flexible(
            child: items.isEmpty
                ? const SizedBox(
                    height: 90,
                    child: Center(
                      child: Text('没有匹配的指针文件', style: TextStyle(color: slate)),
                    ),
                  )
                : ListView.builder(
                    primary: false,
                    shrinkWrap: true,
                    itemCount: items.length,
                    itemBuilder: (_, i) {
                      final entry = items[i];
                      final asset = widget.assets[entry.key];
                      final selected = widget.current == entry.key;
                      return Padding(
                        key: ValueKey(entry.key),
                        padding: const EdgeInsets.symmetric(vertical: 1),
                        child: Material(
                          color: selected
                              ? Theme.of(context).colorScheme.primary
                                    .withValues(alpha: .12)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(6),
                          child: ListTile(
                            selected: selected,
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                            ),
                            leading: SizedBox.square(
                              dimension: 32,
                              child: asset != null && asset.frames.isNotEmpty
                                  ? Image.memory(
                                      asset.frames.first.png,
                                      fit: BoxFit.contain,
                                      filterQuality: FilterQuality.medium,
                                    )
                                  : PointerImage(widget.library, entry.key),
                            ),
                            title: Text(
                              entry.value,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: selected
                                ? const Icon(
                                    FLucideIcons.check,
                                    color: ocean,
                                    size: 17,
                                  )
                                : null,
                            onTap: () => Navigator.pop(context, entry.key),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, ''),
          child: const Text('保留系统指针'),
        ),
        OutlinedButton.icon(
          icon: const Icon(FLucideIcons.folderOpen, size: 16),
          onPressed: () => Navigator.pop(context, '+'),
          label: const Text('从电脑选择 CUR / ANI'),
        ),
      ],
    );
  }
}
