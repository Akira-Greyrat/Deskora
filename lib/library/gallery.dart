import 'package:material_ui/material_ui.dart';

/// A gallery participates in the editor scroll view, keeping both the header
/// and the visible tiles under a single keyboard and scrollbar controller.
class GallerySliver extends StatelessWidget {
  const GallerySliver({
    super.key,
    required this.rows,
    required this.empty,
    required this.maxWidth,
    required this.height,
    required this.tile,
  });

  final Future<List<Map<String, Object?>>>? rows;
  final String empty;
  final double maxWidth, height;
  final Widget Function(Map<String, Object?> item) tile;

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: rows,
    builder: (context, snapshot) {
      if (rows == null || snapshot.hasError) {
        return const SliverToBoxAdapter(child: Text('无法打开本地资源库。'));
      }
      final items = snapshot.data;
      if (items == null) {
        return const SliverToBoxAdapter(child: LinearProgressIndicator());
      }
      if (items.isEmpty) return SliverToBoxAdapter(child: Text(empty));
      return SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: maxWidth,
          mainAxisExtent:
              height +
              (MediaQuery.textScalerOf(context).scale(16) - 16).clamp(0, 48) *
                  1.5,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
        ),
        itemCount: items.length,
        itemBuilder: (_, index) {
          final item = items[index];
          return Tooltip(
            key: ValueKey(item['id']),
            message: item['name'] as String,
            excludeFromSemantics: true,
            child: tile(item),
          );
        },
      );
    },
  );
}
