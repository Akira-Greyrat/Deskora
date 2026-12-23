import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:file_selector/file_selector.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../library/store.dart';

import 'dialog.dart';

Future<String?> pickDesktopAsset(
  Library? library,
  List<String> extensions,
) async {
  if (library == null) throw const FormatException('本地存储不可用');
  final file = await openFile(
    acceptedTypeGroups: [
      XTypeGroup(label: extensions.join(' / '), extensions: extensions),
    ],
  );
  if (file == null) return null;
  return library.ingest(File(file.path));
}

const desktopPages = {
  '壁纸': FLucideIcons.image,
  '图标': FLucideIcons.folder,
  '配色': FLucideIcons.palette,
  '声音': FLucideIcons.music,
};

class DesktopSection extends StatelessWidget {
  const DesktopSection({
    super.key,
    required this.active,
    required this.onNavigate,
    required this.child,
  });
  final String active;
  final ValueChanged<String> onNavigate;
  final Widget child;
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          for (final entry in desktopPages.entries)
            Semantics(
              selected: entry.key == active,
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  backgroundColor: entry.key == active
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(context).colorScheme.surfaceContainerHighest,
                  foregroundColor: entry.key == active
                      ? Theme.of(context).colorScheme.onPrimary
                      : Theme.of(context).colorScheme.onSurface,
                ),
                onPressed: () {
                  if (entry.key != active) onNavigate(entry.key);
                },
                icon: Icon(entry.value, size: 16),
                label: Text(entry.key),
              ),
            ),
        ],
      ),
      const SizedBox(height: 16),
      Expanded(child: child),
    ],
  );
}

/// Editors call leave() before replacing their draft or navigating.
mixin DesktopDraft<T extends StatefulWidget> on State<T> {
  bool dirty = false;
  bool _asking = false;
  late final AppLifecycleListener _listener;
  Future<void> save();
  @override
  void initState() {
    super.initState();
    _listener = AppLifecycleListener(
      onExitRequested: () async =>
          await leave() ? AppExitResponse.exit : AppExitResponse.cancel,
    );
  }

  @override
  void dispose() {
    _listener.dispose();
    super.dispose();
  }

  Future<bool> leave() async {
    if (!dirty) return true;
    if (_asking) return false;
    _asking = true;
    try {
      final result = await showDeskDialog<String>(
        context: context,
        builder: (dialog) => DeskDialog(
          title: const Text('保存当前更改？'),
          content: const Text('舍弃后将丢失未保存的更改。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialog, 'discard'),
              child: const Text('舍弃'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, 'save'),
              child: const Text('保存'),
            ),
          ],
        ),
      );
      if (!mounted) return false;
      if (result == 'save') {
        await save();
        return !dirty;
      }
      return result == 'discard';
    } finally {
      _asking = false;
    }
  }
}
