import 'dart:math';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:forui/forui.dart';

import 'controls.dart';
import 'window.dart';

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
  '我的方案': FLucideIcons.layers,
  '资源库': FLucideIcons.library,
  '输入法皮肤': FLucideIcons.keyboard,
  '我的皮肤': FLucideIcons.copy,
  '灵感模板': FLucideIcons.layoutGrid,
  '我的收藏': FLucideIcons.heart,
  '背景图库': FLucideIcons.images,
  '鼠标指针': FLucideIcons.mousePointer2,
  '其他美化': FLucideIcons.sparkles,
  '还原记录': FLucideIcons.history,
};
const _cream = Color(0xfff7f4ec);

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
  final panelButton = FocusNode(debugLabel: '展开设置');
  final panelScope = FocusScopeNode();
  final shortcuts = <String, FocusNode>{};
  FocusNode? launcher;
  final closed = <String>{};
  bool grain = true;
  int? bucket;
  PaneChoices? choices;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    choices ??= DesktopWindow.choicesOf(context);
    grain = choices?.grain ?? grain;
    final width = MediaQuery.sizeOf(context).width;
    final next = width < 880
        ? 0
        : width < 1030
        ? 1
        : 2;
    if (next != bucket) {
      final state = PaneState.forWidth(width);
      if (bucket != null) {
        state.focus(panes.focused);
        if (state.overlay == panes.overlay) state.collapsed = panes.collapsed;
      }
      state.rail = choices?.rail[next] ?? state.rail;
      state.collapsed = choices?.collapsed[next] ?? state.collapsed;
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
      ...shortcuts.values,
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

  void toggleSettings([String? name]) {
    setState(() {
      panes.collapsed = !panes.collapsed;
      if (!panes.overlay) choices?.collapsed[bucket!] = panes.collapsed;
      if (name != null) closed.remove(name);
    });
    if (!panes.collapsed) launcher = shortcuts[name];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = panes.collapsed ? launcher : null;
      if (target != null && target.context != null) {
        target.requestFocus();
      } else {
        if (panes.overlay && !panes.collapsed) {
          panelScope.requestFocus();
        } else {
          panelButton.requestFocus();
        }
      }
    });
  }

  void navigate(String label) {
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
    final active = name == widget.active;
    final button = TextButton(
      key: ValueKey(name),
      focusNode: nodes[name],
      onPressed: press ?? () => navigate(name),
      style: TextButton.styleFrom(
        foregroundColor: active ? ocean : ink,
        backgroundColor: active ? null : Colors.white38,
        padding: EdgeInsets.zero,
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 40,
            child: Icon(
              icon,
              size: 19,
              semanticLabel: panes.rail ? name : null,
            ),
          ),
          Expanded(
            child: ClipRect(
              child: FadeTransition(
                opacity: reveal,
                child: ExcludeSemantics(
                  excluding: panes.rail,
                  child: OverflowBox(
                    alignment: Alignment.centerLeft,
                    minWidth: 156,
                    maxWidth: 156,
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
                            const Icon(FLucideIcons.circleDot, size: 12),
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
        margin: EdgeInsets.fromLTRB(8, 3, active ? 0 : 8, 3),
        child: CustomPaint(
          painter: active ? const _Tab() : null,
          child: Controls.tip(name, button),
        ),
      ),
    );
  }

  Widget heading(String name) => SizedBox(
    height: 29,
    width: double.infinity,
    child: Stack(
      alignment: Alignment.centerLeft,
      children: [
        FadeTransition(
          opacity: ReverseAnimation(reveal),
          child: const Padding(
            padding: EdgeInsets.only(left: 17),
            child: SizedBox(width: 22, child: Divider(color: Colors.black26)),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 19),
          child: FadeTransition(
            opacity: reveal,
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.clip,
              style: const TextStyle(fontSize: 12, color: Color(0xff344e66)),
            ),
          ),
        ),
      ],
    ),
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
                for (final e in _entries.entries) ...[
                  if (['我的方案', '输入法皮肤', '鼠标指针'].contains(e.key))
                    heading(switch (e.key) {
                      '我的方案' => '工作台',
                      '输入法皮肤' => '皮肤编辑器',
                      _ => '系统外观',
                    }),
                  navItem(e.key, e.value),
                ],
              ],
            ),
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.only(bottom: 9),
        child: Controls.popover(
          Padding(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              width: 170,
              child: Controls.toggle(
                '纸张纹理',
                grain,
                (value) => setState(() {
                  grain = value;
                  choices?.grain = value;
                }),
              ),
            ),
          ),
          (toggle) =>
              navItem('偏好设置', FLucideIcons.slidersHorizontal, press: toggle),
        ),
      ),
    ],
  );

  Widget bar(bool modal) => TitleStrip(
    menu: panes.focused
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
    panel: panes.focused
        ? null
        : SizedBox(
            width: 43,
            height: 34,
            child: Controls.action(
              panes.collapsed ? '展开设置' : '收起设置',
              panes.collapsed
                  ? FLucideIcons.panelRightOpen
                  : FLucideIcons.panelRightClose,
              toggleSettings,
              focusNode: panelButton,
              onEscape: modal ? toggleSettings : null,
            ),
          ),
  );

  Widget rightPane(double width) {
    final small = panes.collapsed;
    final settings = widget.settings;
    return Container(
      key: const ValueKey("settings-panel"),
      width: width,
      decoration: const BoxDecoration(
        color: _cream,
        border: Border(left: BorderSide(color: Colors.black12)),
      ),
      padding: EdgeInsets.symmetric(horizontal: small ? 3 : 20, vertical: 18),
      child: Column(
        children: [
          if (!small) ...[
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                widget.settingsTitle,
                maxLines: 1,
                overflow: .ellipsis,
                style: const TextStyle(fontSize: 18, fontWeight: .bold),
              ),
            ),
            const Divider(height: 28, color: Colors.black12),
          ],
          Expanded(
            child: SingleChildScrollView(
              primary: false,
              child: Stack(
                children: [
                  if (small && settings is SettingsPane)
                    Column(
                      children: [
                        for (final group in settings.groups)
                          Controls.action(
                            group.title,
                            group.icon,
                            () => toggleSettings(group.title),
                            focusNode: shortcuts.putIfAbsent(
                              group.title,
                              () => FocusNode(debugLabel: group.title),
                            ),
                          ),
                      ],
                    ),
                  _HiddenPane(
                    offstage: small,
                    child: SizedBox(
                      width: small ? 0 : null,
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: SizedBox(
                          width: small ? 260 : width - 41,
                          child: settings is SettingsPane
                              ? SettingsPane(settings.groups)
                              : settings,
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
    );
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final modal = panes.overlay && !panes.collapsed && !panes.focused;
    panelScope.traversalEdgeBehavior = modal
        ? TraversalEdgeBehavior.closedLoop
        : TraversalEdgeBehavior.parentScope;
    final right = panes.collapsed ? 56.0 : min(320.0, size.width - 32);
    final padding = size.width > 1300 ? 30.0 : 18.0;
    // The ticker moves the split, while only render objects that change
    // size or opacity need updating. Keep buttons and the editor subtree.
    final nav = _HiddenPane(
      offstage: panes.focused,
      child: ExcludeFocus(excluding: modal, child: navigation()),
    );
    final content = ClipRRect(
      borderRadius: BorderRadius.only(
        topLeft: Radius.circular(panes.focused ? 0 : 16),
      ),
      child: ExcludeFocus(
        excluding: modal,
        child: ColoredBox(
          color: _cream,
          child: Stack(
            children: [
              Positioned.fill(
                right: panes.focused
                    ? 0
                    : modal
                    ? 56
                    : right,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(padding, 14, padding, padding),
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
                                  fontSize: size.width > 1200 ? 25 : 20,
                                  fontWeight: .bold,
                                ),
                              ),
                            ),
                          ),
                          ...widget.actions,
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
              // Anchor the texture to the right edge so the grain
              // stays still while navigation slides.
              if (grain)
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
          if (!modal) ...widget.keyBindings,
          if (modal || panes.focused)
            const SingleActivator(LogicalKeyboardKey.escape): modal
                ? toggleSettings
                : toggleFocus,
        },
        child: Focus(
          autofocus: true,
          child: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0xd3dcebf0),
                  Color(0xb882c7dd),
                  Color(0xdf537ca3),
                ],
              ),
            ),
            child: Column(
              children: [
                bar(modal),
                Expanded(
                  child: AnimatedBuilder(
                    animation: reveal,
                    child: _HiddenPane(
                      offstage: panes.focused,
                      child: FocusScope(
                        node: panelScope,
                        child: rightPane(right),
                      ),
                    ),
                    builder: (context, settings) {
                      final width = 56 + 164 * reveal.value;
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
                            child: settings!,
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

class _Tab extends CustomPainter {
  const _Tab();
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final shape = Path()
      ..moveTo(w, -16)
      ..quadraticBezierTo(w, 0, w - 16, 0)
      ..lineTo(16, 0)
      ..quadraticBezierTo(0, 0, 0, 16)
      ..lineTo(0, h - 16)
      ..quadraticBezierTo(0, h, 16, h)
      ..lineTo(w - 16, h)
      ..quadraticBezierTo(w, h, w, h + 16)
      ..close();
    canvas.drawPath(shape, Paint()..color = _cream);
  }

  @override
  bool shouldRepaint(_Tab oldDelegate) => false;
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
    child: Offstage(offstage: offstage, child: child),
  );
}
