import 'package:flutter/services.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import 'controls.dart';
import 'preferences.dart';
import 'window.dart';

class _IconPicker extends StatefulWidget {
  const _IconPicker();
  @override
  State<_IconPicker> createState() => _IconPickerState();
}

class _IconPickerState extends State<_IconPicker> {
  bool pending = false, failed = false;

  Future<void> select(AppIconScope scope, DeskoraIcon choice) async {
    if (pending) return;
    setState(() {
      pending = true;
      failed = false;
    });
    final success = await scope.select(choice);
    if (mounted) {
      setState(() {
        pending = false;
        failed = !success;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = AppIconScope.of(context);
    final current = scope?.icon ?? DeskoraIcon.porcelain;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            for (final choice in DeskoraIcon.values) ...[
              if (choice != DeskoraIcon.values.first) const SizedBox(width: 8),
              Expanded(
                child: Semantics(
                  selected: current == choice,
                  inMutuallyExclusiveGroup: true,
                  child: TextButton(
                    key: ValueKey('icon-${choice.id}'),
                    onPressed: scope == null || pending
                        ? null
                        : () => select(scope, choice),
                    style: TextButton.styleFrom(
                      foregroundColor: current == choice
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurface,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 12,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                      ),
                      side: BorderSide(
                        color: current == choice
                            ? theme.colorScheme.primary
                            : theme.colorScheme.outline,
                        width: current == choice ? 1.5 : 1,
                      ),
                      backgroundColor: current == choice
                          ? theme.colorScheme.primary.withValues(alpha: .10)
                          : theme.colorScheme.surfaceContainerHighest,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Image.asset(
                              choice.asset,
                              width: 46,
                              height: 46,
                              filterQuality: FilterQuality.medium,
                            ),
                            if (choice == current)
                              Positioned(
                                right: -5,
                                bottom: -4,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    color: Colors.white,
                                  ),
                                  child: Padding(
                                    padding: EdgeInsets.all(2),
                                    child: CircleAvatar(
                                      radius: 9,
                                      backgroundColor:
                                          theme.colorScheme.primary,
                                      child: Icon(
                                        FLucideIcons.check,
                                        size: 13,
                                        color: theme.colorScheme.onPrimary,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            choice.label,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: current == choice
                                  ? FontWeight.w700
                                  : FontWeight.normal,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        if (failed)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              '无法保存图标，请重试。',
              style: TextStyle(color: Color(0xffa83834)),
            ),
          ),
      ],
    );
  }
}

class _ThemePicker extends StatelessWidget {
  const _ThemePicker();
  @override
  Widget build(BuildContext context) {
    final prefs = PreferenceScope.of(context)!;
    final selected = prefs.get(Preference.theme);
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, box) {
        final columns = box.maxWidth < 420 ? 2 : 3;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final entry in Preference.theme.options.entries)
              SizedBox(
                width: (box.maxWidth - 12 * (columns - 1)) / columns,
                child: Semantics(
                  selected: selected == entry.value,
                  inMutuallyExclusiveGroup: true,
                  child: TextButton(
                    key: ValueKey('theme-${entry.value}'),
                    onPressed: () => prefs.set(Preference.theme, entry.value),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.all(9),
                      backgroundColor: scheme.surfaceContainerHighest
                          .withValues(alpha: .48),
                      side: BorderSide(
                        color: selected == entry.value
                            ? scheme.primary
                            : scheme.outlineVariant,
                        width: selected == entry.value ? 2 : 1,
                      ),
                    ),
                    child: Column(
                      children: [
                        _Sample(entry.value),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Icon(
                              selected == entry.value
                                  ? FLucideIcons.circleDot
                                  : FLucideIcons.circle,
                              size: 14,
                              color: selected == entry.value
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                entry.key.split(' · ').last,
                                style: TextStyle(
                                  color: selected == entry.value
                                      ? scheme.primary
                                      : scheme.onSurface,
                                  fontWeight: selected == entry.value
                                      ? .bold
                                      : .normal,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _Sample extends StatelessWidget {
  const _Sample(this.id);
  final String id;
  @override
  Widget build(BuildContext context) {
    final first = DeskoraPalette.byId(id);
    final last = id == 'system' ? DeskoraPalette.byId('charcoal') : first;
    Widget block(Color color) => DecoratedBox(
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(3),
      ),
    );
    return Container(
      height: 62,
      padding: const EdgeInsets.all(7),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        gradient: LinearGradient(
          colors: [first.background, last.background],
          stops: const [.5, .5],
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: first.surface,
                borderRadius: BorderRadius.circular(3),
              ),
              padding: const EdgeInsets.all(4),
              alignment: Alignment.topCenter,
              child: SizedBox(
                height: 6,
                width: double.infinity,
                child: block(first.accent),
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 5,
              children: [
                Expanded(child: block(last.surface)),
                Expanded(child: block(last.surface)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class PreferencesPage extends StatefulWidget {
  const PreferencesPage({super.key});
  @override
  State<PreferencesPage> createState() => _PreferencesPageState();
}

class _PreferencesPageState extends State<PreferencesPage> {
  static const sections = {
    '界面外观': FLucideIcons.palette,
    '启动与布局': FLucideIcons.panelsTopLeft,
    '鼠标指针': FLucideIcons.mousePointer2,
    '输入法快捷键': FLucideIcons.keyboard,
    '本地数据': FLucideIcons.folderOpen,
    '应用图标': FLucideIcons.badgeCheck,
  };
  final anchors = [for (final _ in sections.keys) GlobalKey()];
  int active = 0;
  bool jumping = false;
  Future<void> jump(int i) async {
    setState(() => active = i);
    jumping = true;
    await Scrollable.ensureVisible(
      anchors[i].currentContext!,
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
    jumping = false;
  }

  bool track(ScrollNotification event) {
    if (jumping || event.depth != 0) return false;
    final metrics = event.metrics;
    final origin =
        anchors.first.currentContext!.findRenderObject() as RenderBox;
    final top = origin.localToGlobal(Offset.zero).dy;
    final i = metrics.extentAfter < 1
        ? anchors.length - 1
        : anchors.lastIndexWhere((key) {
            final box = key.currentContext!.findRenderObject() as RenderBox;
            return box.localToGlobal(Offset.zero).dy - top <=
                metrics.pixels + 2;
          });
    if (i >= 0 && i != active) setState(() => active = i);
    return false;
  }

  Widget row(String label, Widget control) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 48),
    child: Row(
      children: [
        Expanded(child: Text(label)),
        const SizedBox(width: 12),
        Flexible(
          child: Align(alignment: Alignment.centerRight, child: control),
        ),
      ],
    ),
  );
  @override
  Widget build(BuildContext context) {
    final prefs = PreferenceScope.of(context)!;
    final colors = Theme.of(context).colorScheme;
    Widget select<T extends Object>(Preference<T> pref) => row(
      pref.label,
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Controls.select(pref.options, prefs.get(pref), (value) {
          if (pref == Preference.layout) {
            DesktopWindow.choicesOf(context)?.cursorLayout = null;
          }
          prefs.set(pref, value);
        }),
      ),
    );
    Widget toggle(Preference<bool> pref) => ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Controls.toggle(
        pref.label,
        prefs.get(pref),
        (v) => prefs.set(pref, v),
      ),
    );
    final path = prefs.libraryPath;
    final groups = <List<Widget>>[
      [
        const Text('主题', style: TextStyle(fontSize: 15, fontWeight: .bold)),
        const SizedBox(height: 12),
        const _ThemePicker(),
        const SizedBox(height: 8),
        select(Preference.accent),
        const Divider(height: 1),
        toggle(Preference.grain),
        toggle(Preference.motion),
        toggle(Preference.tips),
      ],
      [
        select(Preference.start),
        select(Preference.rail),
        select(Preference.panel),
      ],
      [
        select(Preference.layout),
        select(Preference.sort),
        toggle(Preference.pause),
        toggle(Preference.hotspots),
      ],
      [
        for (final e in const {
          '打开皮肤': 'Ctrl + O',
          '保存皮肤': 'Ctrl + S',
          '导出皮肤': 'Ctrl + E',
          '撤销 / 重做': 'Ctrl + Z  /  Ctrl + Y',
        }.entries)
          row(
            e.key,
            Text(
              e.value,
              style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
            ),
          ),
      ],
      [
        Row(
          children: [
            const Expanded(child: Text('资源与备份目录')),
            if (path != null)
              TextButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: path));
                  if (context.mounted) {
                    ScaffoldMessenger.of(context)
                      ..hideCurrentSnackBar()
                      ..showSnackBar(const SnackBar(content: Text('已复制目录路径')));
                  }
                },
                icon: const Icon(FLucideIcons.copy, size: 15),
                label: const Text('复制路径'),
              ),
          ],
        ),
        SelectableText(
          path ?? '本地存储不可用',
          style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
        ),
      ],
      [const _IconPicker()],
    ];
    return LayoutBuilder(
      builder: (context, box) {
        final compact =
            box.maxWidth < 680 ||
            MediaQuery.textScalerOf(context).scale(14) > 20;
        final margin = box.maxWidth > 1000 ? 44.0 : 18.0;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: compact
                  ? 56
                  : box.maxWidth > 1000
                  ? 226
                  : 174,
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 20,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!compact) ...[
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 10),
                        child: Text(
                          '偏好设置',
                          style: TextStyle(fontSize: 21, fontWeight: .bold),
                        ),
                      ),
                      const Divider(height: 32),
                    ],
                    for (final (i, e) in sections.entries.indexed)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Controls.tip(
                          e.key,
                          Semantics(
                            selected: i == active,
                            child: TextButton(
                              key: ValueKey('prefs-$i'),
                              onPressed: () => jump(i),
                              style: TextButton.styleFrom(
                                alignment: compact
                                    ? Alignment.center
                                    : Alignment.centerLeft,
                                minimumSize: const Size(36, 44),
                                padding: EdgeInsets.symmetric(
                                  horizontal: compact ? 0 : 12,
                                ),
                                backgroundColor: i == active
                                    ? colors.primary.withValues(alpha: .13)
                                    : null,
                                foregroundColor: i == active
                                    ? colors.primary
                                    : colors.onSurface,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    e.value,
                                    size: 17,
                                    semanticLabel: compact ? e.key : null,
                                  ),
                                  if (!compact) ...[
                                    const SizedBox(width: 10),
                                    Flexible(
                                      child: Text(
                                        e.key,
                                        style: TextStyle(
                                          fontWeight: i == active
                                              ? .bold
                                              : .normal,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (!compact && !prefs.failed)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 24, 0, 0),
                        child: Text(
                          '改动自动保存',
                          style: TextStyle(
                            color: colors.onSurfaceVariant,
                            fontSize: 12,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const VerticalDivider(width: 1),
            Expanded(
              child: ColoredBox(
                color: colors.surfaceContainerHighest,
                child: NotificationListener<ScrollNotification>(
                  onNotification: track,
                  child: SingleChildScrollView(
                    primary: false,
                    padding: EdgeInsets.fromLTRB(margin, 22, margin, 24),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (prefs.failed)
                          Text(
                            '无法写入偏好设置，本次更改可能仅在当前窗口生效。',
                            style: TextStyle(color: colors.error),
                          ),
                        for (final (i, rows) in groups.indexed)
                          Padding(
                            key: anchors[i],
                            padding: const EdgeInsets.only(bottom: 26),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  sections.keys.elementAt(i),
                                  style: const TextStyle(
                                    fontSize: 19,
                                    fontWeight: .bold,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Container(
                                  padding: const EdgeInsets.all(18),
                                  decoration: BoxDecoration(
                                    color: colors.surface,
                                    borderRadius: BorderRadius.circular(9),
                                    border: Border.all(
                                      color: colors.outlineVariant,
                                    ),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: rows,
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
          ],
        );
      },
    );
  }
}
