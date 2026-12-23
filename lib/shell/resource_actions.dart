import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../library/store.dart';
import 'controls.dart';
import 'dialog.dart';

/// Only reveal managed copies, never a path supplied by a package manifest.
Future<void> revealResources(
  BuildContext context,
  Library library,
  Iterable<String> ids,
) async {
  try {
    final files = [
      for (final id in ids.toSet()) library.resolve(id).absolute.path,
    ];
    if (files.isEmpty) throw const FormatException();
    await const MethodChannel('deskora/window')
        .invokeMethod<void>('revealFiles', files);
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('无法定位文件，请检查本地资源是否完整。')));
    }
  }
}

Future<bool> confirmRemoval(
  BuildContext context,
  String kind,
  String name,
  String detail,
) async =>
    await showDeskDialog<bool>(
      context: context,
      builder: (dialog) => DeskDialog(
        title: Text('删除$kind？'),
        content: Text('将删除「$name」。$detail'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialog).colorScheme.error,
              foregroundColor: Theme.of(dialog).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('删除'),
          ),
        ],
      ),
    ) ==
    true;

Widget resourceAction(
  String label,
  IconData icon,
  VoidCallback onTap, {
  bool destructive = false,
}) => Controls.tip(
  label,
  IconButton(
    style:
        IconButton.styleFrom(
          padding: EdgeInsets.zero,
          minimumSize: const Size.square(28),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        ).copyWith(
          foregroundColor: destructive
              ? WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.hovered)
                      ? const Color(0xffdf4545)
                      : null,
                )
              : null,
        ),
    icon: Icon(icon, size: 16, semanticLabel: label),
    onPressed: onTap,
  ),
);
