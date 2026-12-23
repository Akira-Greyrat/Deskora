import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

class DesktopScrolling extends MaterialScrollBehavior {
  const DesktopScrolling();

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    final controller = details.controller;
    if (controller == null) return child;
    return _ScrollRegion(controller: controller, child: child);
  }
}

// Inset only the paint. RawScrollbar still hit-tests all twelve pixels.
class _Thumb extends RoundedRectangleBorder {
  const _Thumb();

  @override
  void paintInterior(
    Canvas canvas,
    Rect rect,
    Paint paint, {
    TextDirection? textDirection,
  }) {
    final inset = rect.shortestSide / 3;
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect.deflate(inset), const Radius.circular(3)),
      paint,
    );
  }
}

class _ScrollRegion extends StatefulWidget {
  const _ScrollRegion({required this.child, required this.controller});
  final Widget child;
  final ScrollController controller;
  @override
  State<_ScrollRegion> createState() => _ScrollRegionState();
}

class _ScrollRegionState extends State<_ScrollRegion> {
  bool inside = false, focused = false;
  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    onFocusChange: (value) => setState(() => focused = value),
    child: MouseRegion(
      onEnter: (_) => setState(() => inside = true),
      onExit: (_) => setState(() => inside = false),
      child: _DesktopBar(
        controller: widget.controller,
        thumbVisibility: inside || focused ? true : null,
        child: widget.child,
      ),
    ),
  );
}

class _DesktopBar extends RawScrollbar {
  const _DesktopBar({
    required super.child,
    required super.controller,
    super.thumbVisibility,
  }) : super(
         thickness: 12,
         minThumbLength: 40,
         padding: EdgeInsets.zero,
         shape: const _Thumb(),
         fadeDuration: const Duration(milliseconds: 120),
         timeToFade: const Duration(milliseconds: 120),
         trackVisibility: true,
         trackColor: const Color(0x07000033),
         trackBorderColor: Colors.transparent,
         trackRadius: const Radius.circular(7),
         thumbColor: const Color(0x46000830),
       );
  @override
  RawScrollbarState<_DesktopBar> createState() => _DesktopBarState();
}

class _DesktopBarState extends RawScrollbarState<_DesktopBar> {
  bool overThumb = false;
  @override
  void updateScrollbarPainter() {
    super.updateScrollbarPainter();
    if (overThumb) scrollbarPainter.color = const Color(0x7400051d);
  }

  @override
  void handleHover(PointerHoverEvent event) {
    final over = isPointerOverThumb(event.position, event.kind);
    if (over != overThumb) {
      overThumb = over;
      updateScrollbarPainter();
    }
    super.handleHover(event);
  }

  @override
  void handleHoverExit(PointerExitEvent event) {
    overThumb = false;
    updateScrollbarPainter();
    super.handleHoverExit(event);
  }
}
