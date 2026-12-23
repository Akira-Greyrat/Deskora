import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../cursor/decode.dart';
import '../shell/controls.dart';
import '../shell/dialog.dart';
import '../windows/sounds_host.dart';
import 'catalog.dart';
import 'store.dart';

Uint8List _firstImage((String, Uint8List) job) =>
    job.$1 == 'cursor' ? decodeCursor(job.$2).first.png : decodeIcon(job.$2);

/// Serialize expensive decodes so rapid scrolling cannot spawn an isolate
/// for every resource passing through the viewport.
class PreviewQueue {
  Future<void> _tail = Future.value();
  Future<Uint8List?> load(
    Library library,
    ResourceItem item,
    bool Function() visible,
  ) => loadAsset(library, item.id, item.kind, visible, expectedSize: item.size);

  Future<Uint8List?> loadAsset(
    Library library,
    String id,
    String kind,
    bool Function() visible, {
    int? expectedSize,
  }) {
    final next = _tail.then<Uint8List?>((_) async {
      if (!visible()) return null;
      final file = library.resolve(id);
      final size = await file.length();
      if (size > maxResourceBytes ||
          (expectedSize != null && size != expectedSize)) {
        throw const FormatException('资源已变更');
      }
      final bytes = await file.readAsBytes();
      if (!visible()) return null;
      return compute(_firstImage, (kind, bytes));
    });
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }
}

class ResourcePreview extends StatefulWidget {
  const ResourcePreview({
    super.key,
    required this.library,
    required this.item,
    required this.queue,
    this.large = false,
    this.card = false,
  });
  final Library library;
  final ResourceItem item;
  final PreviewQueue queue;
  final bool large;
  final bool card;
  @override
  State<ResourcePreview> createState() => _ResourcePreviewState();
}

class _ResourcePreviewState extends State<ResourcePreview> {
  late final Future<Uint8List?> decoded = widget.queue.load(
    widget.library,
    widget.item,
    () => mounted,
  );
  late final File? image = _image();
  File? _image() {
    try {
      return widget.library.resolve(widget.item.id);
    } on FileSystemException {
      return null;
    } on ArgumentError {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final big = widget.large;
    final item = widget.item;
    final size = big ? 88.0 : 32.0;
    final missing = Icon(
      FLucideIcons.imageOff,
      color: slate,
      size: big ? 40 : 20,
      semanticLabel: '无法预览，文件可能已移动或损坏',
    );
    if (item.kind == 'sound') {
      return Icon(FLucideIcons.audioLines, color: ocean, size: big ? 46 : 22);
    }
    if (item.kind == 'image') {
      final source = image;
      if (source == null) return missing;
      return ClipRRect(
        borderRadius: BorderRadius.circular(9),
        child: Image.file(
          source,
          cacheWidth: big
              ? 1200
              : widget.card
              ? 480
              : 128,
          fit: big ? BoxFit.contain : BoxFit.cover,
          errorBuilder: (_, _, _) => missing,
        ),
      );
    }
    return FutureBuilder<Uint8List?>(
      future: decoded,
      builder: (_, snapshot) {
        if (snapshot.hasError) return missing;
        final data = snapshot.data;
        if (data == null) return const SizedBox.shrink();
        return Center(
          child: Image.memory(
            data,
            width: size,
            height: size,
            fit: BoxFit.contain,
            errorBuilder: (_, _, _) => missing,
          ),
        );
      },
    );
  }
}

class ResourceDetails extends StatefulWidget {
  const ResourceDetails({
    super.key,
    required this.item,
    required this.library,
    required this.queue,
  });
  final ResourceItem item;
  final Library library;
  final PreviewQueue queue;
  @override
  State<ResourceDetails> createState() => _ResourceDetailsState();
}

class _ResourceDetailsState extends State<ResourceDetails> {
  final player = WavePreview();
  String? error;
  @override
  void dispose() {
    player.stop();
    super.dispose();
  }

  Future<void> listen() async {
    try {
      await player.play(widget.library, widget.item.id);
      if (mounted) setState(() => error = null);
    } on Object {
      if (mounted) setState(() => error = '试听失败，请检查音频文件和设备。');
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return DeskDialog(
      title: Text(item.title, overflow: TextOverflow.ellipsis, maxLines: 2),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                height: item.kind == 'image' ? 245 : 130,
                decoration: BoxDecoration(
                  color: const Color(0xffe6eff5),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: ResourcePreview(
                  library: widget.library,
                  item: item,
                  large: true,
                  queue: widget.queue,
                ),
              ),
              if (item.kind == 'sound')
                Wrap(
                  spacing: 8,
                  children: [
                    TextButton.icon(
                      onPressed: listen,
                      icon: const Icon(FLucideIcons.play, size: 16),
                      label: const Text('试听'),
                    ),
                    TextButton.icon(
                      onPressed: player.stop,
                      icon: const Icon(FLucideIcons.square, size: 16),
                      label: const Text('停止'),
                    ),
                  ],
                ),
              if (error != null) Text(error!),
              const SizedBox(height: 14),
              Text(
                '${item.label}   ·   ${item.suffix}   ·   ${item.bytes}',
                style: const TextStyle(color: ocean),
              ),
              const SizedBox(height: 8),
              SelectableText(
                item.names.join('\n'),
                style: const TextStyle(fontSize: 13),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
    );
  }
}
