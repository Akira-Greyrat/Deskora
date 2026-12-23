import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import 'controls.dart';

Future<T?> showDeskDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) => showDialog<T>(
  context: context,
  barrierColor: ink.withValues(alpha: .24),
  builder: builder,
);

class DeskDialog extends StatelessWidget {
  const DeskDialog({
    super.key,
    required this.title,
    required this.content,
    this.actions = const [],
    this.scroll = true,
    this.width = 480,
  });
  final Widget title, content;
  final List<Widget> actions;
  final bool scroll;
  final double width;

  static Future<T?> choose<T>(
    BuildContext context,
    String title,
    Map<T, String> items, {
    String? empty,
  }) {
    final choices = items.entries.toList(growable: false);
    return showDeskDialog<T>(
      context: context,
      builder: (ctx) => DeskDialog(
        title: Text(title),
        scroll: false,
        content: items.isEmpty
            ? Text(empty ?? '暂无可选项')
            : ListView.builder(
                primary: false,
                shrinkWrap: true,
                itemCount: items.length,
                itemBuilder: (_, i) {
                  final entry = choices[i];
                  return ListTile(
                    title: Text(
                      entry.value,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: const Icon(FLucideIcons.chevronRight, size: 15),
                    onTap: () => Navigator.pop(ctx, entry.key),
                  );
                },
              ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Dialog(
    constraints: BoxConstraints(maxWidth: width, maxHeight: 620),
    insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
    backgroundColor: Theme.of(context).colorScheme.surface,
    surfaceTintColor: Colors.transparent,
    elevation: 10,
    shadowColor: const Color(0x500c203c),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
      side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant),
    ),
    clipBehavior: Clip.antiAlias,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 12, 10),
          child: Row(
            children: [
              Expanded(
                child: DefaultTextStyle.merge(
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                  child: title,
                ),
              ),
              Controls.action(
                '关闭弹窗',
                FLucideIcons.x,
                () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Flexible(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: scroll
                ? SingleChildScrollView(primary: false, child: content)
                : content,
          ),
        ),
        if (actions.isNotEmpty) ...[
          const Divider(height: 1),
          ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: actions,
              ),
            ),
          ),
        ],
      ],
    ),
  );
}
