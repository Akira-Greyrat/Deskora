import 'package:flutter/services.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import 'controls.dart';

const _channel = MethodChannel('deskora/window');
const captionWidth = 3 * 46.0;
const titleHeight = 48.0;

// Keep explicit choices while switching editors, without overriding compact
// defaults on a different window size.
class PaneChoices {
  final rail = <int, bool>{};
  final collapsed = <int, bool>{};
  bool grain = true;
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

  @override
  void initState() {
    super.initState();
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
            (states) => close
                ? const Color(0xffc42b1c)
                : Colors.black.withValues(alpha: .06),
          ),
        ),
        onPressed: () => _channel.invokeMethod<void>(command),
        icon: Icon(icon, size: 15, semanticLabel: label),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Stack(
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
  );
}

class TitleStrip extends StatelessWidget implements PreferredSizeWidget {
  const TitleStrip({super.key, this.menu, this.panel});
  final Widget? menu, panel;

  @override
  Size get preferredSize => const Size.fromHeight(titleHeight);

  @override
  Widget build(BuildContext context) => SizedBox(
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
  );
}

class SecondaryPage extends StatelessWidget {
  const SecondaryPage({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => ColoredBox(
    color: const Color(0xffedf2f3),
    child: Column(
      children: [
        const TitleStrip(),
        Expanded(child: child),
      ],
    ),
  );
}
