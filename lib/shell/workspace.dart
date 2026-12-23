import 'dart:math';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:forui/forui.dart';

import 'controls.dart';
import 'window.dart';
import 'preferences.dart';
import 'preferences_page.dart';

class PaneState {
  PaneState.forWidth(double width)
    : rail = width < 1030,
      overlay = width < 880,
      collapsed = width < 880;
  bool rail, collapsed;
  final bool overlay;
  bool focused = false;
  void focus(bool enabled) => focused = enabled;
}

class SettingsPane extends StatelessWidget {
  const SettingsPane(this.groups, {super.key});
  final List<SettingGroup> groups;
  @override
  Widget build(BuildContext context) {
    final state = context.findAncestorStateOfType<_WorkspaceState>()!;
    return Controls.sections(groups, state.closed, state.changeSection);
  }
}

class Workspace extends StatefulWidget {
  const Workspace({
    super.key,
    required this.child,
    required this.settings,
    this.title = '输入法皮肤编辑器',
    this.onNavigate,
    this.active = '输入法皮肤',
    this.settingsTitle = '皮肤设置',
    this.actions = const [],
    this.keyBindings = const {},
  });
  final Widget child, settings;
  final String title, active, settingsTitle;
  final List<Widget> actions;
  final Map<ShortcutActivator, VoidCallback> keyBindings;
  final ValueChanged<String>? onNavigate;
  @override
  State<Workspace> createState() => _WorkspaceState();
}

const _entries = {
  '鼠标指针': FLucideIcons.mousePointer2,
  '输入法皮肤': FLucideIcons.keyboard,
  '桌面背景': FLucideIcons.image,
  '我的方案': FLucideIcons.layers,
};

class _WorkspaceState extends State<Workspace>
    with SingleTickerProviderStateMixin {
  late final railController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
  );
  late final reveal = railController.drive(
    CurveTween(curve: Curves.easeInOutCubic),
  );
  late PaneState panes;
  final nodes = {
    for (final name in _entries.keys) name: FocusNode(debugLabel: name),
  };
  final focusButton = FocusNode(debugLabel: '专注预览');
  final panelButton = FocusNode(debugLabel: '右侧设置栏');
  final panelScope = FocusScopeNode();
  bool preferencesOpen = false;
  int? lastRail, lastPanel;
  final closed = <String>{};
  bool grain = true;
  int? bucket;
  PaneChoices? choices;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    choices ??= DesktopWindow.choicesOf(context);
    final prefs = PreferenceScope.of(context);
    grain = prefs?.get(Preference.grain) ?? true;
    final rail = prefs?.get(Preference.rail) ?? 0;
    final panel = prefs?.get(Preference.panel) ?? 0;
    final railChanged = lastRail != null && rail != lastRail;
    final panelChanged = lastPanel != null && panel != lastPanel;
    if (railChanged) choices?.rail.clear();
    if (panelChanged) choices?.collapsed.clear();
    lastRail = rail;
    lastPanel = panel;
    final width = MediaQuery.sizeOf(context).width;
    final next = width < 880
        ? 0
        : width < 1030
        ? 1
        : 2;
    if (next != bucket || railChanged || panelChanged) {
      final state = PaneState.forWidth(width);
      if (bucket != null) {
        state.focus(panes.focused);
        if (!panelChanged && state.overlay == panes.overlay) {
          state.collapsed = panes.collapsed;
        }
      }
      state.rail =
          choices?.rail[next] ??
          (rail == 0 || next == 0 ? state.rail : rail == 1);
      state.collapsed =
          choices?.collapsed[next] ??
          (panel == 0 || state.overlay ? state.collapsed : panel == 1);
      panes = state;
      railController.value = state.rail ? 0 : 1;
      bucket = next;
    }
  }

  @override
  void dispose() {
    railController.dispose();
    for (final node in [
      panelScope,
      ...nodes.values,
      focusButton,
      panelButton,
    ]) {
      node.dispose();
    }
    super.dispose();
  }

  void changeSection(String title, bool open) => setState(() {
    if (open) {
      closed.remove(title);
    } else {
      closed.add(title);
    }
  });
  void toggleFocus() {
    setState(() => panes.focus(!panes.focused));
    focusButton.requestFocus();
  }

  void toggleSettings() {
    setState(() {
      panes.collapsed = !panes.collapsed;
      if (!panes.overlay) choices?.collapsed[bucket!] = panes.collapsed;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (panes.overlay && !panes.collapsed) {
        panelScope.requestFocus();
      } else {
        panelButton.requestFocus();
      }
    });
  }

  void togglePreferences() =>
      setState(() => preferencesOpen = !preferencesOpen);

  void navigate(String label) {
    if (preferencesOpen) {
      togglePreferences();
      if (label == widget.active) return;
    }
    if (widget.onNavigate != null) {
      widget.onNavigate!(label);
      return;
    }
    if (label != widget.active) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('“$label”尚未接入，当前仅支持输入法皮肤预览。')));
    }
  }

  void toggleNavigation() => setState(() {
    panes.rail = !panes.rail;
    choices?.rail[bucket!] = panes.rail;
    if (MediaQuery.disableAnimationsOf(context)) {
      railController.value = panes.rail ? 0 : 1;
    } else if (panes.rail) {
      railController.reverse();
    } else {
      railController.forward();
    }
  });

  Widget navItem(String name, IconData icon, {VoidCallback? press}) {
    final active = name == (preferencesOpen ? '偏好设置' : widget.active);
    final button = TextButton(
      key: ValueKey(name),
      focusNode: nodes[name],
      onPressed: press ?? () => navigate(name),
      style: TextButton.styleFrom(
        foregroundColor: active
            ? Theme.of(context).colorScheme.primary
            : Theme.of(context).colorScheme.onSurface,
        backgroundColor: active
            ? Theme.of(context).colorScheme.surface
            : Theme.of(context).colorScheme.surface.withValues(alpha: .38),
        padding: EdgeInsets.zero,
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 40,
            child: Icon(
              icon,
              size: 19,
              semanticLabel: preferencesOpen || panes.rail ? name : null,
            ),
          ),
          Expanded(
            child: ClipRect(
              child: FadeTransition(
                opacity: reveal,
                child: ExcludeSemantics(
                  excluding: preferencesOpen || panes.rail,
                  child: OverflowBox(
                    alignment: Alignment.centerLeft,
                    minWidth: 153,
                    maxWidth: 153,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 7),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: .ellipsis,
                              style: TextStyle(
                                fontWeight: active ? .bold : .normal,
                              ),
                            ),
                          ),
                          if (active)
                            Container(
                              width: 6,
                              height: 6,
                              margin: const EdgeInsets.only(right: 8),
                              decoration: BoxDecoration(
                                color: Theme.of(context).colorScheme.primary,
                                shape: BoxShape.circle,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
    return Semantics(
      selected: active,
      child: Container(
        height: 42,
        margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        child: Controls.tip(name, button),
      ),
    );
  }

  Widget utility(String label, IconData icon) => KeyedSubtree(
    key: ValueKey(label),
    child: Controls.action(label, icon, () => navigate(label)),
  );

  Widget navigation() => Column(
    children: [
      Expanded(
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: SingleChildScrollView(
            key: const ValueKey('nav-scroll'),
            primary: false,
            padding: const EdgeInsets.only(top: 4, bottom: 12),
            child: Column(
              children: [
                for (final e in _entries.entries) navItem(e.key, e.value),
              ],
            ),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(bottom: 9),
        child: navItem(
          '偏好设置',
          FLucideIcons.slidersHorizontal,
          press: togglePreferences,
        ),
      ),
    ],
  );

  Widget bar(bool modal) => TitleStrip(
    menu: preferencesOpen
        ? SizedBox(
            width: 56,
            height: titleHeight,
            child: Controls.action(
              "返回",
              FLucideIcons.arrowLeft,
              togglePreferences,
            ),
          )
        : panes.focused
        ? null
        : SizedBox(
            width: 56,
            height: titleHeight,
            child: Center(
              child: ExcludeFocus(
                excluding: modal,
                child: IgnorePointer(
                  ignoring: modal,
                  child: Controls.action(
                    panes.rail ? '展开导航' : '收起导航',
                    FLucideIcons.menu,
                    toggleNavigation,
                  ),
                ),
              ),
            ),
          ),
    panel: panes.focused || preferencesOpen
        ? null
        : Padding(
            padding: const EdgeInsets.only(right: 3),
            child: SizedBox(
              width: 40,
              height: 34,
              child: Controls.tip(
                panes.collapsed ? '展开设置' : '收起设置',
                CallbackShortcuts(
                  bindings: {
                    if (modal)
                      const SingleActivator(LogicalKeyboardKey.escape):
                          toggleSettings,
                  },
                  child: IconButton(
                    focusNode: panelButton,
                    style: IconButton.styleFrom(
                      shape: const LinearBorder(),
                      padding: EdgeInsets.zero,
                      hoverColor: Colors.black.withValues(alpha: .06),
                    ),
                    onPressed: toggleSettings,
                    icon: Semantics(
                      label: panes.collapsed ? '展开设置' : '收起设置',
                      expanded: !panes.collapsed,
                      child: CustomPaint(
                        size: const Size.square(18),
                        painter: _PanelIcon(
                          !panes.collapsed,
                          Theme.of(context).colorScheme,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
  );

  Widget rightPane(double width) => Container(
    key: const ValueKey("settings-panel"),
    width: width,
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surface,
      border: Border(
        left: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
      ),
    ),
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.settingsTitle,
          maxLines: 1,
          overflow: .ellipsis,
          style: const TextStyle(fontSize: 17, fontWeight: .bold),
        ),
        const Divider(height: 26),
        Expanded(
          child: SingleChildScrollView(primary: false, child: widget.settings),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final modal =
        !preferencesOpen && panes.overlay && !panes.collapsed && !panes.focused;
    panelScope.traversalEdgeBehavior = modal
        ? TraversalEdgeBehavior.closedLoop
        : TraversalEdgeBehavior.parentScope;
    final right = min(320.0, size.width - 32);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 160);
    final padding = size.width > 1300 ? 30.0 : 18.0;
    // The ticker moves the split, while only render objects that change
    // size or opacity need updating. Keep buttons and the editor subtree.
    final nav = _HiddenPane(
      offstage: panes.focused,
      child: ExcludeFocus(excluding: modal, child: navigation()),
    );
    final content = ClipRRect(
      borderRadius: BorderRadius.only(
        topLeft: Radius.circular(panes.focused ? 0 : 9),
      ),
      child: ExcludeFocus(
        excluding: modal,
        child: ColoredBox(
          color: Theme.of(context).colorScheme.surface,
          child: Stack(
            children: [
              Positioned.fill(
                // The overlay never reserves editor width, including the
                // first frame after a window or display scale change.
                child: AnimatedPadding(
                  duration: panes.overlay ? Duration.zero : duration,
                  curve: Curves.easeInOutCubic,
                  padding: EdgeInsets.only(
                    right: panes.focused || panes.overlay || panes.collapsed
                        ? 0
                        : right,
                  ),
                  child: _HiddenPane(
                    offstage: preferencesOpen,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(
                        padding,
                        14,
                        padding,
                        padding,
                      ),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Controls.tip(
                                  widget.title,
                                  Text(
                                    widget.title,
                                    maxLines: 1,
                                    overflow: .ellipsis,
                                    style: TextStyle(
                                      fontSize: size.width > 1200 ? 22 : 20,
                                      fontWeight: .bold,
                                    ),
                                  ),
                                ),
                              ),
                              ...widget.actions,
                              if (widget.onNavigate != null &&
                                  widget.active == '输入法皮肤') ...[
                                utility('我的皮肤', FLucideIcons.copy),
                                utility('灵感模板', FLucideIcons.layoutGrid),
                              ],
                              Controls.action(
                                panes.focused ? '退出专注' : '专注预览',
                                panes.focused
                                    ? FLucideIcons.minimize
                                    : FLucideIcons.maximize,
                                toggleFocus,
                                focusNode: focusButton,
                                onEscape: panes.focused ? toggleFocus : null,
                              ),
                            ],
                          ),
                          const SizedBox(height: 14),
                          Expanded(child: widget.child),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (preferencesOpen)
                Positioned.fill(child: const PreferencesPage()),
              if (grain && !preferencesOpen)
                Positioned(
                  top: 0,
                  right: 0,
                  bottom: 0,
                  width: size.width,
                  child: const IgnorePointer(child: _PaperTexture()),
                ),
            ],
          ),
        ),
      ),
    );
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: CallbackShortcuts(
        bindings: {
          if (!modal && !preferencesOpen) ...widget.keyBindings,
          if (preferencesOpen)
            const SingleActivator(LogicalKeyboardKey.escape): togglePreferences,
          if (modal || panes.focused)
            const SingleActivator(LogicalKeyboardKey.escape): modal
                ? toggleSettings
                : toggleFocus,
        },
        child: Focus(
          autofocus: true,
          child: ColoredBox(
            color: Theme.of(context).colorScheme.surface.withValues(
              alpha: Theme.of(context).brightness == Brightness.dark
                  ? .82
                  : .12,
            ),
            child: Column(
              children: [
                bar(modal),
                Expanded(
                  child: AnimatedBuilder(
                    animation: reveal,
                    child: _HiddenPane(
                      offstage: panes.focused || preferencesOpen,
                      child: ExcludeFocus(
                        excluding: panes.collapsed,
                        child: FocusScope(
                          node: panelScope,
                          child: rightPane(right),
                        ),
                      ),
                    ),
                    builder: (context, settings) {
                      final width = preferencesOpen
                          ? 56.0
                          : 56 + 164 * reveal.value;
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          Positioned(
                            left: 0,
                            top: 0,
                            bottom: 0,
                            width: width,
                            child: nav,
                          ),
                          Positioned.fill(
                            left: panes.focused ? 0 : width,
                            child: content,
                          ),
                          if (modal)
                            Positioned.fill(
                              child: GestureDetector(
                                onTap: toggleSettings,
                                child: const ColoredBox(color: Colors.black26),
                              ),
                            ),
                          Positioned(
                            top: 0,
                            bottom: 0,
                            right: 0,
                            child: TweenAnimationBuilder<double>(
                              duration: duration,
                              curve: Curves.easeInOutCubic,
                              tween: Tween(end: panes.collapsed ? 1.0 : 0.0),
                              child: IgnorePointer(
                                ignoring: panes.collapsed,
                                child: settings!,
                              ),
                              builder: (context, t, child) => _HiddenPane(
                                offstage: t == 1,
                                child: FractionalTranslation(
                                  translation: Offset(t, 0),
                                  child: child,
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// One small, DPI-aware tile for the whole canvas. Do not regenerate the
// window's full point cloud on every resize or draw over moving content.
class _PaperTexture extends StatefulWidget {
  const _PaperTexture();
  @override
  State<_PaperTexture> createState() => _PaperTextureState();
}

class _PaperTextureState extends State<_PaperTexture> {
  ui.ImageShader? shader;
  double? ratio;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dpr = MediaQuery.devicePixelRatioOf(context);
    if (ratio == dpr) return;
    ratio = dpr;
    const side = 192.0;
    final size = (side * dpr).ceil();
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)..scale(dpr);
    final random = Random(17);
    canvas.drawPoints(
      ui.PointMode.points,
      List.generate(
        (side * side / 10).round(),
        (_) => Offset(random.nextDouble() * side, random.nextDouble() * side),
      ),
      Paint()
        ..color = const Color(0x080e1520)
        ..strokeWidth = 1,
    );
    final picture = recorder.endRecording();
    final tile = picture.toImageSync(size, size);
    picture.dispose();
    shader?.dispose();
    shader = ui.ImageShader(
      tile,
      TileMode.repeated,
      TileMode.repeated,
      Matrix4.diagonal3Values(1 / dpr, 1 / dpr, 1).storage,
      filterQuality: FilterQuality.none,
    );
    tile.dispose();
  }

  @override
  void dispose() {
    shader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => CustomPaint(painter: _Grain(shader!));
}

class _Grain extends CustomPainter {
  const _Grain(this.shader);
  final ui.ImageShader shader;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(_Grain oldDelegate) => shader != oldDelegate.shader;
}

class _HiddenPane extends StatelessWidget {
  const _HiddenPane({required this.offstage, required this.child});
  final bool offstage;
  final Widget child;
  @override
  Widget build(BuildContext context) => ExcludeFocus(
    excluding: offstage,
    child: TickerMode(
      enabled: !offstage,
      child: Offstage(offstage: offstage, child: child),
    ),
  );
}

// Keep the outline fixed; the filled strip mirrors the visible settings pane.
class _PanelIcon extends CustomPainter {
  const _PanelIcon(this.open, this.colors);
  final ColorScheme colors;
  final bool open;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    if (open) {
      canvas.drawRect(
        const Rect.fromLTRB(15.5, 4, 21.5, 20),
        Paint()..color = colors.primary.withValues(alpha: .45),
      );
    }
    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.7
      ..color = (open ? colors.primary : colors.onSurface);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTRB(2, 3.5, 22, 20.5),
        const Radius.circular(2),
      ),
      stroke,
    );
    canvas.drawLine(const Offset(15.5, 4), const Offset(15.5, 20), stroke);
  }

  @override
  bool shouldRepaint(_PanelIcon oldDelegate) =>
      open != oldDelegate.open || colors != oldDelegate.colors;
}
