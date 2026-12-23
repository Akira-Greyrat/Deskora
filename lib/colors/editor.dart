import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../apply/coordinator.dart';
import '../apply/review_view.dart';
import '../library/store.dart';
import '../packages/format.dart';
import '../shell/controls.dart';
import '../shell/desktop.dart';
import '../shell/workspace.dart';
import 'module.dart';

class ColorEditor extends StatefulWidget {
  const ColorEditor({
    super.key,
    required this.library,
    required this.coordinator,
    required this.onNavigate,
  });
  final Library? library;
  final Coordinator? coordinator;
  final ValueChanged<String> onNavigate;
  @override
  State<ColorEditor> createState() => _ColorEditorState();
}

class _ColorEditorState extends State<ColorEditor>
    with DesktopDraft<ColorEditor> {
  final name = TextEditingController(text: '我的配色');
  static const defaults = {
    'systemDark': true,
    'appsDark': false,
    'accent': '#2869AD',
    'transparency': true,
  };
  final values = <String, Object?>{...defaults};
  final selected = {...ColorModule.keys};
  Map<String, Object?> get config => {
    for (final key in selected) key: values[key],
  };
  int revision = 0;
  void edit() {
    dirty = true;
    revision++;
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
    if (page != '其他美化' && await leave() && mounted) widget.onNavigate(page);
  }

  @override
  Future<void> save() async {
    final title = name.text.trim();
    final current = revision;
    if (title.isEmpty || selected.isEmpty) return notice('请填写名称并勾选配色项');
    try {
      await widget.library!.save('colors', title, config, {});
      if (!mounted) return;
      if (current == revision) dirty = false;
      notice('已保存「$title」');
    } catch (_) {
      if (mounted) notice('保存失败，请检查本地资源库。');
    }
  }

  Future<void> open() async {
    try {
      final rows = await widget.library!.versions('colors');
      if (!mounted) return;
      if (rows.isEmpty) return notice('还没有保存的配色版本');
      final row = await showDialog<Map<String, Object?>>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('打开配色版本'),
          children: [
            for (final row in rows)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, row),
                child: Text('${row["name"]}  ·  #${row["id"]}'),
              ),
          ],
        ),
      );
      if (row == null || !mounted) return;
      final data = ColorModule().parse(
        await widget.library!.loadVersion(row['id'] as int),
      );
      if (!mounted || !await leave() || !mounted) return;
      setState(() {
        values
          ..clear()
          ..addAll(defaults)
          ..addAll(data);
        selected
          ..clear()
          ..addAll(data.keys);
        name.text = row['name'] as String;
        revision++;
        dirty = false;
      });
    } catch (_) {
      if (mounted) notice('无法打开此配色版本。');
    }
  }

  void review() {
    final bundle = Bundle(
      kind: 'scheme',
      name: name.text.trim(),
      modules: {'colors': config},
      assets: {},
    );
    Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) =>
            ReviewView(bundle: bundle, coordinator: widget.coordinator!),
      ),
    );
  }

  void update(String key, Object value) => setState(() {
    values[key] = value;
    edit();
  });
  Color paint(String hex) =>
      Color(0xff000000 | int.parse(hex.substring(1), radix: 16));
  Widget include(String key, String label) => Row(
    children: [
      Checkbox(
        key: ValueKey('include.$key'),
        semanticLabel: '保存$label',
        value: selected.contains(key),
        onChanged: (v) => setState(() {
          if (v == true) {
            selected.add(key);
          } else {
            selected.remove(key);
          }
          edit();
        }),
      ),
      Expanded(child: Text(label)),
      SizedBox(
        width: 105,
        child: Controls.select(
          key == 'transparency'
              ? const {'开启': true, '关闭': false}
              : const {'深色': true, '浅色': false},
          values[key] as bool,
          (v) => update(key, v),
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => Workspace(
    title: '系统配色',
    active: '其他美化',
    settingsTitle: '配色设置',
    onNavigate: navigate,
    settings: SettingsPane([
      SettingGroup(
        '外观',
        FLucideIcons.monitor,
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('只保存和应用勾选项。未勾选项仍可预览。'),
            const SizedBox(height: 10),
            include('systemDark', '系统模式'),
            include('appsDark', '应用模式'),
            include('transparency', '透明效果'),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Checkbox(
                      key: const ValueKey('include.accent'),
                      semanticLabel: '保存强调色',
                      value: selected.contains('accent'),
                      onChanged: (v) => setState(() {
                        if (v == true) {
                          selected.add('accent');
                        } else {
                          selected.remove('accent');
                        }
                        edit();
                      }),
                    ),
                    const Text('强调色'),
                  ],
                ),
                Text(values['accent'] as String),
              ],
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final hex in [
                  '#2869AD',
                  '#147A87',
                  '#38805B',
                  '#A96823',
                  '#C34E45',
                  '#B13175',
                  '#7550BA',
                  '#505970',
                ])
                  IconButton.filled(
                    tooltip: hex,
                    style: IconButton.styleFrom(
                      backgroundColor: paint(hex),
                      foregroundColor: Colors.white,
                    ),
                    onPressed: () => update('accent', hex),
                    icon: Icon(
                      values['accent'] == hex ? FLucideIcons.check : null,
                      size: 18,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
      SettingGroup(
        '配色版本',
        FLucideIcons.layers,
        Column(
          children: [
            TextField(
              controller: name,
              onChanged: (_) => edit(),
              decoration: const InputDecoration(labelText: '配色名称'),
            ),
            const SizedBox(height: 12),
            FButton(
              onPress: selected.isNotEmpty && widget.library != null
                  ? save
                  : null,
              child: const Text('保存配色'),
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
        Text('当前构建未验证，仅可预览。使用对比度主题或受系统策略限制时，无法自动更改配色。'),
      ),
    ]),
    child: DesktopSection(
      active: '配色',
      onNavigate: navigate,
      child: Center(child: FittedBox(child: sample(context))),
    ),
  );

  Widget sample(BuildContext context) {
    final extra =
        (MediaQuery.textScalerOf(context).scale(17) - 17).clamp(
          0.0,
          double.infinity,
        ) *
        6;
    final dark = values['appsDark'] == true,
        system = values['systemDark'] == true;
    final alpha = values['transparency'] == true ? 0.8 : 1.0;
    final accent = paint(values['accent'] as String);
    final fg = dark ? Colors.white : ink;
    final bg = dark ? const Color(0xff182030) : Colors.white;
    final bar = system ? ink : Colors.white;
    return Container(
      width: 740,
      height: 490 + extra,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        image: const DecorationImage(
          image: AssetImage('assets/coast.jpg'),
          fit: BoxFit.cover,
        ),
      ),
      child: Column(
        children: [
          Expanded(
            child: Center(
              child: Container(
                width: 514,
                height: 302 + extra,
                clipBehavior: Clip.antiAlias,
                decoration: BoxDecoration(
                  color: bg.withValues(alpha: alpha),
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: const [
                    BoxShadow(
                      blurRadius: 32,
                      color: Colors.black26,
                      offset: Offset(0, 12),
                    ),
                  ],
                ),
                child: DefaultTextStyle.merge(
                  style: TextStyle(
                    color: fg,
                    fontSize: 17,
                    fontFamily: 'Microsoft YaHei UI',
                  ),
                  child: IconTheme(
                    data: IconThemeData(color: fg, size: 19),
                    child: Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(18),
                          child: Row(
                            children: [
                              Icon(FLucideIcons.palette, color: accent),
                              const SizedBox(width: 10),
                              const Text('个性化'),
                              const Spacer(),
                              const Icon(FLucideIcons.minus),
                              const SizedBox(width: 22),
                              const Icon(FLucideIcons.square, size: 15),
                              const SizedBox(width: 22),
                              const Icon(FLucideIcons.x),
                            ],
                          ),
                        ),
                        Expanded(
                          child: Row(
                            children: [
                              SizedBox(
                                width: 74,
                                child: Column(
                                  mainAxisAlignment:
                                      MainAxisAlignment.spaceEvenly,
                                  children: [
                                    const Icon(FLucideIcons.house),
                                    Icon(
                                      FLucideIcons.palette,
                                      color: accent,
                                      size: 24,
                                    ),
                                    const Icon(FLucideIcons.image),
                                    const Icon(FLucideIcons.settings),
                                  ],
                                ),
                              ),
                              Expanded(
                                child: Container(
                                  color: bg,
                                  padding: const EdgeInsets.all(28),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      const Text(
                                        '颜色',
                                        style: TextStyle(
                                          fontSize: 28,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                      Row(
                                        children: [
                                          const Text('窗口强调色'),
                                          const Spacer(),
                                          CircleAvatar(
                                            radius: 14,
                                            backgroundColor: accent,
                                          ),
                                        ],
                                      ),
                                      LinearProgressIndicator(
                                        value: .66,
                                        color: accent,
                                        backgroundColor: fg.withValues(
                                          alpha: .12,
                                        ),
                                        minHeight: 6,
                                      ),
                                      Align(
                                        alignment: Alignment.centerRight,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 32,
                                            vertical: 9,
                                          ),
                                          decoration: BoxDecoration(
                                            color: accent,
                                            borderRadius: BorderRadius.circular(
                                              7,
                                            ),
                                          ),
                                          child: Text(
                                            '确定',
                                            style: TextStyle(
                                              color:
                                                  ThemeData.estimateBrightnessForColor(
                                                        accent,
                                                      ) ==
                                                      Brightness.dark
                                                  ? Colors.white
                                                  : ink,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          Container(
            height: 56,
            color: bar.withValues(alpha: alpha),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (final icon in [
                  FLucideIcons.layoutGrid,
                  FLucideIcons.search,
                  FLucideIcons.folder,
                  FLucideIcons.image,
                  FLucideIcons.settings,
                ])
                  Container(
                    width: 56,
                    height: 48,
                    decoration: BoxDecoration(
                      border: Border(
                        bottom: BorderSide(
                          color: icon == FLucideIcons.settings
                              ? accent
                              : Colors.transparent,
                          width: 4,
                        ),
                      ),
                    ),
                    child: Icon(
                      icon,
                      color: system ? Colors.white : ink,
                      size: 24,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
