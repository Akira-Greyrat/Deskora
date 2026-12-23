import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../apply/coordinator.dart';
import '../apply/review_view.dart';
import '../library/catalog.dart';
import '../library/store.dart';
import '../packages/archive_io.dart';
import '../packages/format.dart';
import '../shell/controls.dart';
import '../shell/desktop.dart';
import '../shell/workspace.dart';
import 'decode.dart';
import 'roles.dart';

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
};
const _maxInfBytes = 256 * 1024;
const _maxPreviewBytes = 64 * 1024 * 1024;

class CursorAsset {
  const CursorAsset(this.name, this.frames);

  final String name;
  final List<CursorFrame> frames;
}

class CursorSet {
  const CursorSet(this.name, this.assets, this.roles, this.conflicts);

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
        if (cursorExtension(relative) != null ||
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

Future<Uint8List> _readFile(File file, int limit) async {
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

int _previewLength(CursorAsset asset) => asset.frames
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
      final bytes = await _readFile(file, _maxInfBytes);
      infs.add((p.posix.dirname(relative), _infText(bytes)));
      continue;
    }
    if (cursorExtension(relative) == null) continue;
    try {
      final bytes = await _readFile(file, maxResourceBytes);
      inputBytes += bytes.length;
      if (inputBytes > maxZipBytes) throw const FormatException('指针包大小超限');
      final id = sha256.convert(bytes).toString();
      if (!assets.containsKey(id)) {
        final asset = CursorAsset(relative, await decodeCursorPreview(bytes));
        previewBytes += _previewLength(asset);
        if (previewBytes > _maxPreviewBytes) {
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
  await library.ingestAll(sources);
  return CursorSet(name, assets, {
    for (final entry in mapped.roles.entries) entry.key: ids[entry.value]!,
  }, mapped.conflicts);
}

Future<CursorSet> openCursorSet(Library library, int id, String name) async {
  final config = await library.loadVersion(id);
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
        await _readFile(library.resolve(assetId), maxResourceBytes),
      );
      final asset = CursorAsset(names[assetId]!, frames);
      previewBytes += _previewLength(asset);
      if (previewBytes > _maxPreviewBytes) {
        throw const FormatException('预览图像总量超限');
      }
      assets[assetId] = asset;
    }
    roles[role] = assetId;
  }
  return CursorSet(name, assets, roles, {});
}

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
  var hotspots = true;
  String? status;

  @override
  void initState() {
    super.initState();
    dirty = widget.initial != null;
  }

  @override
  void dispose() {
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
      if (mounted) setState(() => status = '操作失败，请检查文件及资源库。');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<T?> _dialog<T>(WidgetBuilder builder) =>
      Controls.dialog<T>(context, builder);

  @override
  Future<bool> leave() async => !busy && await super.leave();

  Future<void> _replace(Future<void> Function() action) async {
    // Saving from the prompt needs its own _run before the replacement starts.
    if (await leave() && mounted) await _run(action);
  }

  void _load(CursorSet draft, {required bool changed}) {
    if (!mounted) return;
    setState(() {
      name.text = draft.name;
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
    _load(await importCursorSet(widget.library!, path), changed: true);
  });

  Future<void> _open() => _replace(() async {
    final library = widget.library!;
    final rows = await library.versions('cursor');
    if (!mounted) return;
    final selected = await _choose('打开已保存的指针方案', {
      for (final row in rows) '${row['id']}': Text(row['name'] as String),
    }, empty: '还没有已保存的指针方案。');
    if (selected == null) return;
    final id = int.parse(selected);
    final title = rows.firstWhere((row) => row['id'] == id)['name']! as String;
    _load(await openCursorSet(library, id, title), changed: false);
  });

  Future<String?> _choose(
    String title,
    Map<String, Widget> options, {
    String? empty,
  }) => _dialog<String>(
    (dialog) => _CursorDialog(
      title: Text(title),
      body: SizedBox(
        width: 420,
        height: options.isEmpty
            ? 44
            : (options.length * 48).clamp(48, 300).toDouble(),
        child: options.isEmpty
            ? Text(empty ?? '没有可用指针。')
            : ListView(
                children: [
                  for (final entry in options.entries)
                    ListTile(
                      title: entry.value,
                      onTap: () => Navigator.pop(dialog, entry.key),
                    ),
                ],
              ),
      ),
      actions: [
        FButton(
          variant: FButtonVariant.outline,
          onPress: () => Navigator.pop(dialog),
          child: const Text('关闭'),
        ),
      ],
    ),
  );

  Future<void> _assign(String role) => _run(() async {
    final library = widget.library!;
    final records = await library.catalog(kind: 'cursor');
    if (!mounted) return;
    final id = await _choose('选择${cursorRoles[role]}指针', {
      '': const Text('留空 · 保留当前系统指针'),
      for (final entry in assets.entries) entry.key: Text(entry.value.name),
      for (final row in records)
        if (!assets.containsKey(row['id']))
          row['id']! as String: Text(
            row['name']! as String,
            overflow: TextOverflow.ellipsis,
          ),
    });
    if (id == null || !mounted) return;
    CursorAsset? added;
    if (id.isNotEmpty && !assets.containsKey(id)) {
      final frames = await decodeCursorPreview(
        await _readFile(library.resolve(id), maxResourceBytes),
      );
      final title =
          records.firstWhere((row) => row['id'] == id)['name']! as String;
      added = CursorAsset(title, frames);
      final retained = assets.values.fold(
        0,
        (sum, asset) => sum + _previewLength(asset),
      );
      if (retained + _previewLength(added) > _maxPreviewBytes) {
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
    await widget.library!.save('cursor', title, {
      'roles': roles,
    }, roles.values.toSet());
    if (!mounted) return;
    setState(() {
      dirty = false;
      status = '指针方案已保存。';
    });
  });

  void _review() {
    final title = name.text.trim();
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ReviewView(
          bundle: Bundle(
            kind: 'scheme',
            name: title.isEmpty ? '指针方案' : title,
            modules: {
              'cursor': {'roles': Map<String, String>.of(roles)},
            },
            assets: roles.values.toSet(),
          ),
          coordinator: widget.coordinator!,
        ),
      ),
    );
  }

  Future<void> _navigate(String label) async {
    if (label == '鼠标指针' || busy) return;
    if (widget.canNavigateAway?.call(label) != false && !await leave()) return;
    if (mounted) widget.onNavigate(label);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.library != null && !busy;
    return Workspace(
      active: '鼠标指针',
      title: '鼠标指针 · 预览版',
      settingsTitle: '预览选项',
      onNavigate: _navigate,
      settings: SettingsPane([
        SettingGroup(
          '动画与热点',
          FLucideIcons.crosshair,
          Column(
            children: [
              Controls.toggle(
                '暂停动画',
                paused,
                (value) => setState(() => paused = value),
              ),
              const SizedBox(height: 12),
              Controls.toggle(
                '显示热点',
                hotspots,
                (value) => setState(() => hotspots = value),
              ),
            ],
          ),
        ),
        const SettingGroup(
          '角色映射',
          FLucideIcons.mousePointer2,
          Text('选择一个角色可更换指针。留空的角色保留当前系统指针。保存的版本可用于搭配方案。'),
        ),
      ]),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                icon: const Icon(FLucideIcons.upload, size: 16),
                label: const Text('导入文件 / ZIP'),
                onPressed: enabled ? () => _pick(folder: false) : null,
              ),
              OutlinedButton.icon(
                icon: const Icon(FLucideIcons.folderOpen, size: 16),
                label: const Text('导入文件夹'),
                onPressed: enabled ? () => _pick(folder: true) : null,
              ),
              OutlinedButton.icon(
                icon: const Icon(FLucideIcons.history, size: 16),
                label: const Text('打开已保存'),
                onPressed: enabled ? _open : null,
              ),
              FilledButton.icon(
                icon: const Icon(FLucideIcons.save, size: 16),
                label: const Text('保存方案'),
                onPressed:
                    enabled && dirty && roles.isNotEmpty && conflicts.isEmpty
                    ? save
                    : null,
              ),
              if (widget.coordinator != null)
                OutlinedButton.icon(
                  icon: const Icon(FLucideIcons.listChecks, size: 16),
                  label: const Text('检查变更'),
                  onPressed: enabled && roles.isNotEmpty && conflicts.isEmpty
                      ? _review
                      : null,
                ),
            ],
          ),
          const SizedBox(height: 12),
          FTextField(
            label: const Text('指针方案名称'),
            control: .managed(
              controller: name,
              onChange: (_) {
                if (!busy) setState(() => dirty = true);
              },
            ),
            enabled: enabled,
          ),
          const SizedBox(height: 8),
          if (busy) const LinearProgressIndicator(),
          Text(
            widget.library == null
                ? '无法打开本地资源库。'
                : status ??
                      '已分配 ${roles.length} / ${cursorRoles.length} 个角色'
                          '${conflicts.isEmpty ? '' : ' · ${conflicts.length} 项待确认'}',
            style: const TextStyle(color: ocean),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: GridView.extent(
              maxCrossAxisExtent: 165,
              mainAxisExtent: 135,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              children: [
                for (final entry in cursorRoles.entries)
                  _roleCard(
                    entry.key,
                    entry.value,
                    assets[roles[entry.key]],
                    conflicts.contains(entry.key),
                    enabled ? () => _assign(entry.key) : null,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _roleCard(
    String role,
    String label,
    CursorAsset? asset,
    bool conflict,
    VoidCallback? choose,
  ) => Material(
    color: Colors.white.withValues(alpha: 0.55),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(
        color: conflict
            ? Colors.orange.shade800
            : ocean.withValues(alpha: 0.20),
      ),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: choose,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600, color: ink),
            ),
            if (asset == null)
              Icon(
                _placeholders[role] ?? FLucideIcons.mousePointer2,
                size: 26,
                color: slate,
              )
            else
              _FramePreview(
                key: ObjectKey(asset),
                frames: asset.frames,
                paused: paused,
                hotspots: hotspots,
              ),
            Tooltip(
              message: asset?.name ?? (conflict ? '点击确认角色' : '点击分配指针'),
              child: Text(
                asset?.name ?? (conflict ? '待确认' : '未分配'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: conflict ? Colors.brown.shade800 : slate,
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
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
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(_FramePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.paused != widget.paused) _schedule();
  }

  void _schedule() {
    timer?.cancel();
    if (widget.paused || widget.frames.length < 2) return;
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
        48 / (frame.width > frame.height ? frame.width : frame.height);
    return Column(
      children: [
        SizedBox.square(
          dimension: 48,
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
                    filterQuality: FilterQuality.none,
                  ),
                  if (widget.hotspots)
                    Positioned(
                      left: (frame.x + 0.5) * scale - 5,
                      top: (frame.y + 0.5) * scale - 5,
                      child: const Icon(
                        FLucideIcons.crosshair,
                        size: 10,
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

class _CursorDialog extends StatelessWidget {
  const _CursorDialog({required this.title, required this.actions, this.body});
  final Widget title;
  final Widget? body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DefaultTextStyle.merge(
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            child: title,
          ),
          if (body != null) ...[const SizedBox(height: 12), body!],
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: actions,
          ),
        ],
      ),
    ),
  );
}
