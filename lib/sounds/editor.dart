import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../apply/coordinator.dart';
import '../apply/review_view.dart';
import '../library/catalog.dart';
import '../library/store.dart';
import '../packages/format.dart';
import '../shell/controls.dart';
import '../shell/desktop.dart';
import '../shell/dialog.dart';
import '../shell/workspace.dart';
import '../windows/sounds_host.dart';
import 'module.dart';

class SoundEditor extends StatefulWidget {
  const SoundEditor({
    super.key,
    required this.library,
    required this.coordinator,
    required this.onNavigate,
  });
  final Library? library;
  final Coordinator? coordinator;
  final ValueChanged<String> onNavigate;
  @override
  State<SoundEditor> createState() => _SoundEditorState();
}

class _SoundEditorState extends State<SoundEditor>
    with DesktopDraft<SoundEditor> {
  final name = TextEditingController(text: '我的声音');

  final player = WavePreview();
  final selected = <String, String>{};
  final clips = <String, String>{};
  Map<String, Object?> get config => {
    'events': {...selected},
  };
  Set<String> get refs => selected.values.where(SoundModule.isAsset).toSet();
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      final rows = await widget.library?.catalog(kind: 'sound');
      if (!mounted || rows == null) return;
      setState(() {
        for (final row in rows) {
          clips[row['id'] as String] = row['name'] as String;
        }
      });
    } catch (_) {
      if (mounted) notice('无法读取声音资源');
    }
  }

  Future<void> preview(String id) async {
    try {
      await player.play(widget.library!, id);
    } catch (_) {
      if (mounted) notice('试听失败，请检查 WAV 文件和音频设备。');
    }
  }

  int revision = 0;
  void edit() {
    dirty = true;
    revision++;
  }

  @override
  void dispose() {
    player.stop();
    name.dispose();
    super.dispose();
  }

  void notice(String message) =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
  Future<void> navigate(String page) async {
    player.stop();
    if (page != '桌面背景' && await leave() && mounted) widget.onNavigate(page);
  }

  @override
  Future<void> save() async {
    final title = name.text.trim();
    final current = revision;
    if (title.isEmpty || selected.isEmpty) return notice('请填写名称并选择事件');
    try {
      await widget.library!.save('sounds', title, config, refs);
      if (!mounted) return;
      if (current == revision) dirty = false;
      notice('已保存「$title」');
    } catch (_) {
      if (mounted) notice('保存失败，请检查本地存储。');
    }
  }

  Future<void> open() async {
    player.stop();
    try {
      final rows = await widget.library!.versions('sounds');
      if (!mounted) return;
      if (rows.isEmpty) return notice('还没有保存的声音版本');
      final row = await DeskDialog.choose<Map<String, Object?>>(
        context,
        '打开声音版本',
        {for (final row in rows) row: '${row["name"]}  ·  #${row["id"]}'},
      );
      if (row == null || !mounted) return;
      final data = SoundModule().parse(
        await widget.library!.loadVersion(row['id'] as int),
      );
      if (!mounted || !await leave() || !mounted) return;
      setState(() {
        selected
          ..clear()
          ..addAll(data['events'] as Map<String, String>);
        name.text = row['name'] as String;
        revision++;
        dirty = false;
      });
    } catch (_) {
      if (mounted) notice('无法打开此声音版本。');
    }
  }

  void review() {
    player.stop();
    final bundle = Bundle(
      kind: 'scheme',
      name: name.text.trim(),
      modules: {'sounds': config},
      assets: refs,
    );
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            ReviewView(bundle: bundle, coordinator: widget.coordinator!),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Workspace(
    title: '系统声音',
    active: '桌面背景',
    settingsTitle: '声音设置',
    onNavigate: navigate,
    settings: SettingsPane([
      SettingGroup(
        '事件分配',
        FLucideIcons.music,
        Column(
          spacing: Controls.settingsGap,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '已选择 ${selected.length} 个事件',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),

            const Text('选择无声、系统默认或已导入的 WAV。设为「保持原样」可取消分配。'),
            if (clips.isEmpty)
              TextButton.icon(
                onPressed: () async {
                  try {
                    final id = await pickDesktopAsset(widget.library, ['wav']);
                    if (!mounted || id == null) return;
                    await load();
                  } catch (_) {
                    if (mounted) notice('导入失败，请检查文件格式。');
                  }
                },
                icon: const Icon(FLucideIcons.folder),
                label: const Text('导入 WAV'),
              ),
          ],
        ),
      ),
      SettingGroup(
        '声音版本',
        FLucideIcons.layers,
        Column(
          spacing: Controls.settingsGap,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              controller: name,
              onChanged: (_) => edit(),
              decoration: const InputDecoration(labelText: '声音名称'),
            ),

            FButton(
              onPress: selected.isNotEmpty && widget.library != null
                  ? save
                  : null,
              child: const Text('保存声音'),
            ),
            TextButton(
              onPressed: widget.library == null ? null : open,
              child: const Text('打开已保存版本'),
            ),
            OutlinedButton(
              onPressed: selected.isNotEmpty && widget.coordinator != null
                  ? review
                  : null,
              child: const Text('预览变更'),
            ),
          ],
        ),
      ),

      const SettingGroup(
        '应用条件',
        FLucideIcons.info,
        Text('当前系统构建未验证，仅可预览。试听使用当前音量，系统静音时不会发声。'),
      ),
    ]),
    child: DesktopSection(
      active: '声音',
      onNavigate: navigate,
      child: ListView(
        children: [
          Row(
            children: [
              Icon(
                FLucideIcons.music,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  '事件音效',
                  style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
                ),
              ),
              TextButton.icon(
                onPressed: player.stop,
                icon: const Icon(FLucideIcons.square, size: 16),
                label: const Text('停止试听'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          for (final event in SoundModule.events.entries)
            row(event.key, event.value),
        ],
      ),
    ),
  );
  Widget row(String key, String label) {
    final value = selected[key] ?? 'keep';
    final assigned = value != 'keep';
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: assigned
            ? colors.primary.withValues(alpha: .07)
            : colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        children: [
          Icon(
            value == 'silent' ? FLucideIcons.volumeX : FLucideIcons.bell,
            size: 18,
            color: assigned ? colors.primary : colors.onSurfaceVariant,
          ),
          const SizedBox(width: 10),
          Expanded(flex: 2, child: Text(label)),
          Expanded(
            flex: 3,
            child: Controls.select<String>(
              {
                '保持原样': 'keep',
                '无声': 'silent',
                '系统默认': 'default',
                for (final clip in clips.entries)
                  '${clip.value} · ${clip.key.substring(0, 6)}': clip.key,
                if (SoundModule.isAsset(value) && !clips.containsKey(value))
                  '资源不可用': value,
              },
              value,
              (v) {
                player.stop();
                setState(() {
                  if (v == 'keep') {
                    selected.remove(key);
                  } else {
                    selected[key] = v;
                  }
                  edit();
                });
              },
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: clips.containsKey(value) ? '试听$label' : '分配 WAV 后可试听',
            icon: const Icon(FLucideIcons.play, size: 18),
            onPressed: clips.containsKey(value) ? () => preview(value) : null,
          ),
        ],
      ),
    );
  }
}
