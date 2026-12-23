import 'package:flutter/services.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import 'preferences.dart';

const _channel = MethodChannel('deskora/window');

enum DeskoraIcon {
  graphite(1, '曜石银', 'assets/deskora_graphite.png'),
  cobalt(3, '钴蓝', 'assets/deskora_cobalt.png'),
  porcelain(7, '暖瓷白', 'assets/deskora.png');

  const DeskoraIcon(this.id, this.label, this.asset);
  final int id;
  final String label, asset;

  static DeskoraIcon fromId(int? id) =>
      values.where((choice) => choice.id == id).firstOrNull ?? porcelain;
}

class AppIconScope extends InheritedWidget {
  const AppIconScope({
    super.key,
    required this.icon,
    required this.select,
    required super.child,
  });
  final DeskoraIcon icon;
  final Future<bool> Function(DeskoraIcon) select;
  static AppIconScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppIconScope>();
  @override
  bool updateShouldNotify(AppIconScope oldWidget) => icon != oldWidget.icon;
}

const captionWidth = 3 * 46.0;
const titleHeight = 48.0;

/// Windows supplies the Acrylic backdrop using the system brightness.
/// Keep the frame independent of the editor's palette and accent.
class WindowGlass extends StatelessWidget {
  const WindowGlass({super.key, required this.child});
  final Widget child;

  static DeskoraPalette paletteOf(BuildContext context) => DeskoraPalette.byId(
    MediaQuery.platformBrightnessOf(context) == Brightness.dark
        ? 'charcoal'
        : 'paper',
  );

  @override
  Widget build(BuildContext context) => ColoredBox(
    key: const ValueKey('window-glass'),
    color: paletteOf(context).surface.withValues(alpha: .12),
    child: child,
  );
}

// Keep explicit choices while switching editors, without overriding compact
// defaults on a different window size.
class PaneChoices {
  final rail = <int, bool>{};
  final collapsed = <int, bool>{};
  int? cursorLayout;
}

class DesktopWindow extends StatefulWidget {
  const DesktopWindow({super.key, required this.child});
  final Widget child;

  static PaneChoices? choicesOf(BuildContext context) =>
      context.findAncestorStateOfType<_DesktopWindowState>()?.panes;

  @override
  State<DesktopWindow> createState() => _DesktopWindowState();
}

class _DesktopWindowState extends State<DesktopWindow> {
  final panes = PaneChoices();
  bool maximized = false;
  DeskoraIcon icon = DeskoraIcon.porcelain;
  bool selecting = false;
  Future<void> _readIcon() async {
    try {
      final saved = DeskoraIcon.fromId(
        await _channel.invokeMethod<int>('getAppIcon'),
      );
      if (mounted && !selecting && saved != icon) setState(() => icon = saved);
    } on MissingPluginException {
      // Standalone Flutter previews use the bundled default.
    } on PlatformException {
      debugPrint('无法读取图标偏好，将使用暖瓷白。');
    }
  }

  Future<bool> _selectIcon(DeskoraIcon choice) async {
    if (selecting) return false;
    if (choice == icon) return true;
    selecting = true;
    try {
      await _channel.invokeMethod<void>('setAppIcon', choice.id);
      if (mounted) setState(() => icon = choice);
      return true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    } finally {
      selecting = false;
    }
  }

  @override
  void initState() {
    super.initState();
    _readIcon();
    _channel.setMethodCallHandler((call) async {
      if (mounted && call.method == 'maximized') {
        setState(() => maximized = call.arguments as bool);
      }
    });
  }

  @override
  void dispose() {
    _channel.setMethodCallHandler(null);
    super.dispose();
  }

  Widget button(String label, IconData icon, String command) {
    final close = command == 'close';
    final ink = WindowGlass.paletteOf(context).text;
    return SizedBox(
      width: 46,
      height: 34,
      child: IconButton(
        style: ButtonStyle(
          padding: const WidgetStatePropertyAll(EdgeInsets.zero),
          shape: const WidgetStatePropertyAll(LinearBorder()),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => close && states.contains(WidgetState.hovered)
                ? Colors.white
                : ink,
          ),
          overlayColor: WidgetStateProperty.resolveWith(
            (states) =>
                close ? const Color(0xffc42b1c) : ink.withValues(alpha: .07),
          ),
        ),
        onPressed: () => _channel.invokeMethod<void>(command),
        icon: Icon(icon, size: 15, semanticLabel: label),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AppIconScope(
    icon: icon,
    select: _selectIcon,
    child: Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        // Always available, including on review pages and modal routes.
        Positioned(
          top: 0,
          right: 0,
          child: Material(
            type: MaterialType.transparency,
            child: Row(
              children: [
                button('最小化', FLucideIcons.minus, 'minimize'),
                button(
                  maximized ? '还原窗口' : '最大化',
                  maximized ? FLucideIcons.copy : FLucideIcons.square,
                  'toggle',
                ),
                button('关闭窗口', FLucideIcons.x, 'close'),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

class TitleStrip extends StatelessWidget implements PreferredSizeWidget {
  const TitleStrip({super.key, this.menu, this.panel});
  final Widget? menu, panel;

  @override
  Size get preferredSize => const Size.fromHeight(titleHeight);

  @override
  Widget build(BuildContext context) => IconButtonTheme(
    data: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: WindowGlass.paletteOf(context).text,
      ).merge(IconButtonTheme.of(context).style),
    ),
    child: SizedBox(
      height: titleHeight,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ?menu,
          Expanded(
            child: GestureDetector(
              key: const ValueKey('window-drag'),
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) => _channel.invokeMethod<void>('drag'),
              onDoubleTap: () => _channel.invokeMethod<void>('toggle'),
              child: const SizedBox.expand(),
            ),
          ),
          ?panel,
          const SizedBox(width: captionWidth),
        ],
      ),
    ),
  );
}

class SecondaryPage extends StatelessWidget {
  const SecondaryPage({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Column(
    children: [
      const WindowGlass(child: TitleStrip()),
      Expanded(child: child),
    ],
  );
}
