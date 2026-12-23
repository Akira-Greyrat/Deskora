import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../library/store.dart';
import '../shell/controls.dart';
import '../shell/resource_actions.dart';
import '../shell/window.dart';
import 'cursor_module.dart';
import 'decode.dart';
import 'roles.dart';
import 'sets.dart';

const _modes = [
  ('列表', FLucideIcons.list),
  ('卡片', FLucideIcons.layoutGrid),
  ('封面', FLucideIcons.image),
];

class LayoutSwitch extends StatelessWidget {
  const LayoutSwitch(this.index, this.change, {super.key});
  final int index;
  final ValueChanged<int> change;
  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      borderRadius: BorderRadius.circular(6),
    ),
    padding: const EdgeInsets.all(3),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, (label, icon)) in _modes.indexed)
          Semantics(
            selected: index == i,
            child: Controls.tip(
              label,
              TextButton(
                key: ValueKey('view-$i'),
                style: TextButton.styleFrom(
                  backgroundColor: index == i
                      ? Theme.of(context).colorScheme.surface
                      : null,
                  foregroundColor: index == i
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(context).colorScheme.onSurfaceVariant,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(6),
                  ),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  minimumSize: const Size(36, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: () => change(i),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 16, semanticLabel: label),
                    if (MediaQuery.sizeOf(context).width >= 1200 &&
                        MediaQuery.textScalerOf(context).scale(14) < 19) ...[
                      const SizedBox(width: 6),
                      Text(label, style: const TextStyle(fontSize: 13)),
                    ],
                  ],
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

Uint8List _decode((String, String) input) =>
    decodeCursor(readCursorAsset(File(input.$1), input.$2)).first.png;

class PointerImage extends StatefulWidget {
  const PointerImage(this.library, this.id, {super.key});
  final Library library;
  final String id;
  @override
  State<PointerImage> createState() => _PointerImageState();
}

class _PointerImageState extends State<PointerImage> {
  Future<Uint8List> render() async =>
      compute(_decode, (widget.library.resolve(widget.id).path, widget.id));
  late Future<Uint8List> image = render();
  @override
  void didUpdateWidget(PointerImage old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id || old.library != widget.library) image = render();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: image,
    builder: (_, s) => s.hasData
        ? Image.memory(
            s.data!,
            fit: BoxFit.contain,
            filterQuality: FilterQuality.medium,
          )
        : s.hasError
        ? const Icon(FLucideIcons.imageOff, color: slate)
        : const SizedBox.shrink(),
  );
}

class SuiteShelf extends StatelessWidget {
  const SuiteShelf({
    super.key,
    required this.library,
    required this.rows,
    required this.mode,
    required this.open,
    required this.export,
    required this.remove,
    required this.pickFolder,
  });
  final Library library;
  final List<SuiteInfo> rows;
  final int mode;
  final ValueChanged<SuiteInfo> open, export, remove;
  final VoidCallback pickFolder;
  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Image.asset(
                (AppIconScope.of(context)?.icon ?? DeskoraIcon.porcelain).asset,
                height: 80,
              ),
              const SizedBox(height: 18),
              const Text(
                '导入第一套鼠标指针',
                style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              const Text('拖入套件文件夹或 ZIP 压缩包', textAlign: TextAlign.center),
              const SizedBox(height: 22),
              FilledButton.icon(
                onPressed: pickFolder,
                icon: const Icon(FLucideIcons.folderOpen, size: 17),
                label: const Text('选择套件文件夹'),
              ),
            ],
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (_, b) {
        // Let sidebars change the number of cards per row, not their size.
        const cardWidth = 288.0, gap = 16.0, gutter = 5.0;
        final available = math.max(0.0, b.maxWidth - gutter);
        final cols = mode == 0
            ? 1
            : mode == 1
            ? math.max(1, ((available + gap) / (cardWidth + gap)).floor())
            : ((b.maxWidth + 16) / 520).floor().clamp(1, 3);
        final width = (available - gap * (cols - 1)) / cols;
        final spare = mode == 1
            ? math.max(0.0, (width - cardWidth) * cols)
            : 0.0;
        final height = MediaQuery.textScalerOf(context).scale(15) * 2.6 + 38;
        return GridView.builder(
          key: PageStorageKey('cursor-shelf-$mode'),
          padding: EdgeInsets.only(bottom: 12, right: gutter + spare),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            crossAxisSpacing: gap,
            mainAxisSpacing: mode == 0 ? 8 : gap,
            mainAxisExtent:
                height +
                (mode == 0
                    ? 0
                    : mode == 1
                    ? 130
                    : width * 9 / 16),
          ),
          itemCount: rows.length,
          itemBuilder: (_, i) => tile(context, rows[i], height),
        );
      },
    );
  }

  Widget tile(BuildContext context, SuiteInfo item, double height) {
    final first = item.roles['Arrow'] ?? item.roles.values.first;
    final animated = item.roles.values.any((id) {
      try {
        return library.resolve(id).path.toLowerCase().endsWith('.ani');
      } catch (_) {
        return false;
      }
    });
    final footer = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Row(
        children: [
          if (mode == 0) ...[
            SizedBox.square(dimension: 48, child: PointerImage(library, first)),
            const SizedBox(width: 14),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  item.name,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 3),
                Text(
                  '${animated ? "动态" : "静态"}  ·  ${item.roles.length} 个状态${item.size != null ? "  ·  ${item.size} px" : ""}',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          resourceAction(
            '打开文件所在位置',
            FLucideIcons.folderOpen,
            () => revealResources(context, library, item.roles.values),
          ),
          resourceAction('导出套件', FLucideIcons.download, () => export(item)),
          resourceAction(
            '删除套件',
            FLucideIcons.trash2,
            () => remove(item),
            destructive: true,
          ),
        ],
      ),
    );
    return Material(
      color: Theme.of(context).colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('suite-${item.id}'),
        onTap: () => open(item),
        child: mode == 0
            ? footer
            : Column(
                children: [
                  Expanded(
                    child: SizedBox(
                      width: double.infinity,
                      child: mode == 2
                          ? artwork(item)
                          : DecoratedBox(
                              decoration: const BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.bottomRight,
                                  colors: [
                                    Color(0xffeaf6ff),
                                    Color(0xffd4e6f5),
                                  ],
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: PointerImage(library, first),
                              ),
                            ),
                    ),
                  ),
                  SizedBox(height: height, child: footer),
                ],
              ),
      ),
    );
  }

  Widget artwork(SuiteInfo item) {
    if (item.cover case final id?) {
      try {
        return Image.file(
          library.resolve(id),
          fit: BoxFit.contain,
          cacheWidth: 1344,
          errorBuilder: (_, _, _) => generated(item),
        );
      } on Object {
        return generated(item);
      }
    }
    return generated(item);
  }

  Widget generated(SuiteInfo item) => ColoredBox(
    color: const Color(0xffedf5fb),
    child: FittedBox(
      fit: BoxFit.contain,
      child: SizedBox(
        width: 900,
        height: 504,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(32, 22, 32, 20),
          child: MediaQuery.withNoTextScaling(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${item.name}  ·  鼠标指针样式预览',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 24,
                    color: ink,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 14),
                Expanded(
                  child: GridView.count(
                    primary: false,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisCount: 6,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    children: [
                      for (final e in cursorRoles.entries)
                        Container(
                          decoration: BoxDecoration(
                            color: Colors.white,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: sky.withValues(alpha: .6),
                            ),
                          ),
                          padding: const EdgeInsets.all(7),
                          child: Column(
                            children: [
                              Expanded(
                                child: item.roles[e.key] != null
                                    ? PointerImage(library, item.roles[e.key]!)
                                    : const Center(
                                        child: Icon(
                                          FLucideIcons.minus,
                                          color: slate,
                                        ),
                                      ),
                              ),
                              Text(
                                e.value,
                                style: const TextStyle(
                                  color: ink,
                                  fontSize: 15,
                                ),
                              ),
                            ],
                          ),
                        ),
                      Center(
                        child: Text(
                          '${item.roles.length} / 17',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            color: ocean,
                            fontSize: 22,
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
  );
}
