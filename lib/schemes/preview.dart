import 'dart:typed_data';

import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../cursor/decode.dart';
import '../ime/draft.dart';
import '../ime/preview.dart';
import '../library/store.dart';
import '../shell/controls.dart';

/// An illustrative desktop built exclusively from portable data. No screenshot,
/// machine-specific filename, supplied preview or document content is used.
class SchemePreview extends StatefulWidget {
  const SchemePreview({
    super.key,
    required this.library,
    required this.modules,
  });
  final Library library;
  final Map<String, Map<String, Object?>> modules;
  @override
  State<SchemePreview> createState() => _SchemePreviewState();
}

class _SchemePreviewState extends State<SchemePreview> {
  final cache = <String, Uint8List>{};
  String? screen;

  Widget image(String id, {BoxFit fit = BoxFit.cover, ImeDraft? draft}) {
    const missing = Center(child: Icon(FLucideIcons.imageOff));
    try {
      final light = draft?.light ?? 65;
      return Image.file(
        widget.library.resolve(id),
        cacheWidth: 1024,
        fit: fit,
        color: draft == null
            ? null
            : (light < 65 ? Colors.black : Colors.white).withValues(
                alpha: light < 65 ? (65 - light) / 65 : (light - 65) / 35,
              ),
        colorBlendMode: BlendMode.srcATop,
        errorBuilder: (_, _, _) => missing,
      );
    } catch (_) {
      return missing;
    }
  }

  Widget picture(String id, {bool cursor = false}) {
    try {
      if (cache.length > 16) cache.clear();
      final bytes = cache.putIfAbsent(id, () {
        final raw = widget.library.resolve(id).readAsBytesSync();
        return cursor ? decodeCursor(raw).first.png : decodeIcon(raw);
      });
      return Image.memory(
        bytes,
        width: cursor ? 28 : 36,
        height: cursor ? 28 : 36,
      );
    } catch (_) {
      return const Icon(FLucideIcons.imageOff);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.modules;
    final colors = data['colors'];
    final accent = parseHex(colors?['accent'] as String? ?? '#2B558A');
    final dark = colors?['systemDark'] == true;
    final front = dark ? Colors.white : ink;
    final images = data['wallpaper']?['images'] as Map<String, String>?;
    final wallpaper = images?[screen] ?? images?.values.first;
    final icons = data['icons']?['targets'] as Map<String, String>?;
    final roles = data['cursor']?['roles'] as Map<String, String>?;
    final pointer = roles?['Arrow'] ?? roles?.values.first;
    final sound = data['sounds']?['events'] as Map<String, String>?;
    return Container(
      height: 208,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [const Color(0xffe4efef), accent],
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (wallpaper != null)
            image(
              wallpaper,
              fit: switch (data['wallpaper']?['fit']) {
                'fit' => BoxFit.contain,
                'stretch' => BoxFit.fill,
                _ => BoxFit.cover,
              },
            ),
          Positioned(
            left: 14,
            top: 12,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: ink.withValues(alpha: .68),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: 5,
                  horizontal: 10,
                ),
                child: Text(
                  data.isEmpty ? '桌面预览' : '模拟预览  ·  ${data.length} 类',
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
            ),
          ),
          if (images != null && images.length > 1)
            Positioned(
              top: 4,
              right: 6,
              child: PopupMenuButton<String>(
                tooltip: '切换预览屏幕',
                icon: const Icon(FLucideIcons.monitor),
                onSelected: (s) => setState(() => screen = s),
                itemBuilder: (_) => [
                  for (final s in images.keys)
                    PopupMenuItem(
                      value: s,
                      child: Text('屏幕 ${s.substring(6)}'),
                    ),
                ],
              ),
            ),
          if (icons != null)
            Positioned(
              left: 14,
              top: 56,
              child: Column(
                children: [
                  for (final id in icons.values.take(2))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: picture(id),
                    ),
                ],
              ),
            ),
          if (data.isEmpty)
            const Center(
              child: Text(
                '从下方选择已保存的版本',
                style: TextStyle(color: ink, fontWeight: FontWeight.bold),
              ),
            ),
          if (data['ime'] case final config?)
            Center(child: candidates(ImeDraft.fromMap(config))),
          if (pointer != null)
            Align(
              alignment: const Alignment(.70, .38),
              child: picture(pointer, cursor: true),
            ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              height: 34,
              color: (dark ? ink : Colors.white).withValues(
                alpha: colors?['transparency'] == false ? 1 : .82,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(FLucideIcons.layoutGrid, size: 18, color: accent),
                  const SizedBox(width: 18),
                  Icon(FLucideIcons.search, size: 16, color: front),
                  const SizedBox(width: 18),
                  Icon(FLucideIcons.folder, size: 17, color: front),
                  if (sound != null) ...[
                    const SizedBox(width: 18),
                    Icon(
                      sound.values.every((s) => s == 'silent')
                          ? FLucideIcons.volumeX
                          : FLucideIcons.volume2,
                      size: 17,
                      color: front,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget candidates(ImeDraft draft) => FractionallySizedBox(
    widthFactor: .65,
    child: Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [
          BoxShadow(
            color: Colors.black26,
            blurRadius: 16,
            offset: Offset(0, 5),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          if (draft.image case final String id)
            Positioned.fill(
              child: image(
                id,
                draft: draft,
                fit: switch (draft.fit) {
                  'contain' => BoxFit.contain,
                  'cover' => BoxFit.cover,
                  _ => BoxFit.fill,
                },
              ),
            ),
          Positioned.fill(
            child: ColoredBox(
              color: Colors.white.withValues(alpha: draft.shade / 100),
            ),
          ),
          Center(
            widthFactor: 1,
            heightFactor: 1,
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 10 + draft.size * 5,
              ),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: parseHex(draft.highlight),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '1  海岸',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: draft.font.toDouble(),
                        ),
                      ),
                    ),
                    Text(
                      '   2  海安   3  海岸线',
                      style: TextStyle(
                        color: parseHex(draft.color),
                        fontSize: draft.font.toDouble(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
