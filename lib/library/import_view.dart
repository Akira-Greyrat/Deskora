import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../shell/controls.dart';
import '../shell/dialog.dart';
import 'catalog.dart';
import 'import_session.dart';
import 'resource_preview.dart';
import 'store.dart';

export 'import_session.dart';

class ImportView extends StatefulWidget {
  const ImportView({
    super.key,
    required this.library,
    this.session,
    this.onBundle,
    this.onCursor,
    this.initialKind,
    this.searchNode,
    this.initialFavoritesOnly = false,
  });

  final Library library;
  final ImportSession? session;
  final ImportHandler? onBundle, onCursor;
  final String? initialKind;
  final FocusNode? searchNode;
  final bool initialFavoritesOnly;

  @override
  State<ImportView> createState() => _ImportViewState();
}

class _ImportViewState extends State<ImportView> {
  final query = TextEditingController();
  late final searchFocus = widget.searchNode ?? FocusNode();
  final scroll = ScrollController();
  final queue = PreviewQueue();
  late bool grid = widget.initialKind == 'image';
  late String kind = widget.initialKind ?? '';
  late bool favoritesOnly = widget.initialFavoritesOnly;
  bool hovering = false;
  late final session = widget.session ?? ImportSession();
  late int revision;
  bool get busy => session.busy;
  String? error;
  List<ImportResult> get results => session.results;
  List<ResourceItem>? items;
  List<ResourceItem> visible = [];
  String text = '';
  int generation = 0;

  @override
  void initState() {
    super.initState();
    revision = session.revision;
    session.addListener(onBatch);
    reload();
  }

  @override
  void dispose() {
    session.removeListener(onBatch);
    if (widget.session == null) session.dispose();
    scroll.dispose();
    query.dispose();
    if (widget.searchNode == null) searchFocus.dispose();
    super.dispose();
  }

  Future<void> reload() async {
    final token = ++generation;
    try {
      final data = await ResourceItem.read(widget.library);
      if (!mounted || generation != token) return;
      if (scroll.hasClients && scroll.offset > 0 && items != null) {
        // Keep the current sequence while the user is browsing. Otherwise
        // names that sort before the viewport move the row under the cursor.
        final fresh = {for (final item in data) item.id: item};
        items = [
          for (final previous in items!) ?fresh.remove(previous.id),
          ...fresh.values,
        ];
      } else {
        items = data;
      }
      error = null;
      filter(keepOffset: true);
    } on Exception {
      if (mounted && generation == token) setState(() => error = '无法读取资源库。');
    }
  }

  void filter({bool reset = false, bool keepOffset = false}) {
    final needle = query.text.trim().toLowerCase();
    if (!keepOffset && scroll.hasClients && scroll.offset != 0) {
      scroll.jumpTo(0);
    }
    setState(() {
      if (reset) {
        kind = '';
        favoritesOnly = false;
        query.clear();
      }
      text = reset ? '' : needle;
      final all = items ?? const <ResourceItem>[];
      visible = kind.isEmpty && !favoritesOnly && text.isEmpty
          ? all
          : all
                .where(
                  (item) =>
                      (kind.isEmpty || item.kind == kind) &&
                      (!favoritesOnly || item.favorite) &&
                      (text.isEmpty || item.keywords.contains(text)),
                )
                .toList(growable: false);
    });
  }

  void focusSearch() {
    searchFocus.requestFocus();
    query.selection = TextSelection(
      baseOffset: 0,
      extentOffset: query.text.length,
    );
  }

  void onBatch() {
    if (!mounted) return;
    setState(() {
      if (busy) error = null;
    });
    if (revision != session.revision) {
      revision = session.revision;
      reload();
    }
  }

  Future<void> select(Future<Iterable<String>> Function() choose) =>
      session.start(
        widget.library,
        choose,
        onBundle: widget.onBundle,
        onCursor: widget.onCursor,
      );

  Widget importProgress() => ValueListenableBuilder(
    valueListenable: session.progress,
    builder: (_, job, _) => Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                job.stopping
                    ? '正在停止，已完成的项目会保留'
                    : job.name.isEmpty
                    ? '正在读取所选路径…'
                    : '正在导入 · ${job.name}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: ink, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              Text(
                '已处理 ${job.done}${job.total == null ? "" : " / ${job.total}"} 项  ·  成功 ${job.success} 项',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: ocean),
              ),
              if ((job.total ?? 0) > 1) ...[
                const SizedBox(height: 6),
                LinearProgressIndicator(
                  value: job.done / job.total!,
                  semanticsLabel: '文件导入进度',
                ),
              ],
            ],
          ),
        ),
        TextButton.icon(
          onPressed: job.stopping ? null : session.cancel,
          icon: const Icon(FLucideIcons.square, size: 14),
          label: Text(job.stopping ? '正在停止' : '停止导入'),
        ),
      ],
    ),
  );

  Future<void> toggleFavorite(ResourceItem item) async {
    final value = !item.favorite;
    try {
      await widget.library.favorite(item.id, value);
      if (!mounted) return;
      setState(() {
        item.favorite = value;
        if (favoritesOnly && !value) {
          visible = visible.where((i) => i != item).toList();
        }
      });
    } on Exception {
      if (mounted) setState(() => error = '无法更新收藏。');
    }
  }

  String status(ImportStatus status) => switch (status) {
    ImportStatus.success => '导入成功',
    ImportStatus.missing => '缺项',
    ImportStatus.unsupported => '类型不支持',
    ImportStatus.corrupt => '文件损坏',
  };

  Future<void> showResults() {
    final all = session.results;
    final missed = all
        .where((r) => r.status != ImportStatus.success)
        .toList(growable: false);
    var issuesOnly = missed.isNotEmpty && missed.length < all.length;
    final stopped = session.stopped;
    return showDeskDialog<void>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (context, refresh) {
          final rows = issuesOnly ? missed : all;
          return DeskDialog(
            title: Text(stopped ? '已停止导入' : '导入结果'),
            content: SizedBox(
              width: 490,
              height: 380,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (stopped) const Text('已保留成功导入的项目，其余文件未继续处理。'),
                  if (missed.isNotEmpty && missed.length < all.length)
                    Row(
                      children: [
                        TextButton(
                          onPressed: () => refresh(() => issuesOnly = false),
                          style: TextButton.styleFrom(
                            backgroundColor: !issuesOnly
                                ? sky.withValues(alpha: .18)
                                : null,
                          ),
                          child: Text('全部 ${all.length}'),
                        ),
                        const SizedBox(width: 6),
                        TextButton(
                          onPressed: () => refresh(() => issuesOnly = true),
                          style: TextButton.styleFrom(
                            backgroundColor: issuesOnly
                                ? sky.withValues(alpha: .18)
                                : null,
                          ),
                          child: Text('未导入 ${missed.length}'),
                        ),
                      ],
                    )
                  else if (all.isNotEmpty)
                    Text(
                      missed.isEmpty
                          ? '成功导入 ${all.length} 项'
                          : '未导入 ${missed.length} 项',
                    ),
                  const Divider(),
                  Expanded(
                    child: rows.isEmpty
                        ? const Center(child: Text('未处理任何文件'))
                        : ListView.builder(
                            key: ValueKey(issuesOnly),
                            itemCount: rows.length,
                            itemBuilder: (_, index) {
                              final result = rows[index];
                              final ok = result.status == ImportStatus.success;
                              return ListTile(
                                contentPadding: EdgeInsets.zero,
                                dense: true,
                                leading: Icon(
                                  ok
                                      ? FLucideIcons.circleCheck
                                      : FLucideIcons.circleAlert,
                                  size: 18,
                                  color: ok
                                      ? ocean
                                      : Theme.of(context).colorScheme.error,
                                ),
                                title: Text(result.name),
                                subtitle: Text(
                                  [
                                    status(result.status),
                                    ?result.detail,
                                  ].join(' · '),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog),
                child: const Text('关闭'),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget dropArea(bool wide) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    decoration: BoxDecoration(
      color: hovering ? const Color(0xffdbedff) : const Color(0xffe6eef2),
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: hovering ? ocean : const Color(0xffc9dce6)),
    ),
    child: busy
        ? importProgress()
        : Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (wide) ...[
                const Icon(FLucideIcons.cloudUpload, color: ocean, size: 22),
                const Text(
                  '拖放文件或文件夹到这里',
                  style: TextStyle(color: ink, fontWeight: FontWeight.w500),
                ),
                const SizedBox(width: 8),
              ],
              FilledButton.icon(
                onPressed: () => select(
                  () async => (await openFiles()).map((file) => file.path),
                ),
                icon: const Icon(FLucideIcons.fileUp, size: 16),
                label: const Text('选择文件'),
              ),
              OutlinedButton.icon(
                onPressed: () => select(() async {
                  final directory = await getDirectoryPath();
                  return [?directory];
                }),
                icon: const Icon(FLucideIcons.folderOpen, size: 16),
                label: const Text('选择文件夹'),
              ),
            ],
          ),
  );

  Widget filters(bool wide) {
    final input = TextField(
      key: const ValueKey('resource-search'),
      controller: query,
      focusNode: searchFocus,
      decoration: InputDecoration(
        hintText: '按名称搜索',
        isDense: true,
        filled: true,
        fillColor: Colors.white70,
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
        enabledBorder: OutlineInputBorder(
          borderSide: const BorderSide(color: Colors.black12),
          borderRadius: BorderRadius.circular(10),
        ),
        focusedBorder: OutlineInputBorder(
          borderSide: const BorderSide(color: ocean),
          borderRadius: BorderRadius.circular(10),
        ),
        prefixIcon: const Icon(FLucideIcons.search, size: 17),
        suffixIcon: query.text.isEmpty
            ? const Center(
                widthFactor: 1,
                child: Text(
                  'Ctrl+F  ',
                  style: TextStyle(fontSize: 11, color: slate),
                ),
              )
            : IconButton(
                tooltip: '清空搜索',
                onPressed: () {
                  query.clear();
                  filter();
                  focusSearch();
                },
                icon: const Icon(FLucideIcons.x, size: 16),
              ),
      ),
      onChanged: (_) => filter(),
    );
    final controls = [
      SizedBox(
        width: 122,
        child: Controls.select(
          {
            '全部类别': '',
            for (final item in resourceLabels.entries) item.value: item.key,
          },
          kind,
          (value) {
            kind = value;
            filter();
          },
        ),
      ),
      SizedBox(
        width: 132,
        child: Controls.toggle('仅收藏', favoritesOnly, (value) {
          favoritesOnly = value;
          filter();
        }),
      ),
    ];
    return wide
        ? Row(
            children: [
              Expanded(child: input),
              const SizedBox(width: 12),
              controls.first,
              const SizedBox(width: 14),
              controls.last,
            ],
          )
        : Column(
            children: [
              input,
              const SizedBox(height: 6),
              Wrap(
                spacing: 14,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: controls,
              ),
            ],
          );
  }

  void details(ResourceItem item) => showDeskDialog<void>(
    context: context,
    builder: (_) =>
        ResourceDetails(item: item, library: widget.library, queue: queue),
  );

  Widget favoriteButton(ResourceItem item) => IconButton(
    tooltip: item.favorite ? '取消收藏' : '收藏',
    icon: Icon(
      item.favorite ? FLucideIcons.heartMinus : FLucideIcons.heart,
      size: 19,
      color: item.favorite ? ocean : slate,
    ),
    onPressed: () => toggleFavorite(item),
  );

  Widget itemTile(ResourceItem item) {
    final alias = text.isNotEmpty && !item.title.toLowerCase().contains(text)
        ? item.names.where((n) => n.toLowerCase().contains(text)).firstOrNull
        : null;
    if (grid) {
      return Material(
        key: ValueKey(item.id),
        color: Colors.white60,
        clipBehavior: Clip.antiAlias,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: () => details(item),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ColoredBox(
                  color: const Color(0xffe6eef2),
                  child: ResourcePreview(
                    library: widget.library,
                    item: item,
                    queue: queue,
                    card: true,
                  ),
                ),
              ),
              Row(
                children: [
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      alias ?? item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w500),
                    ),
                  ),
                  favoriteButton(item),
                ],
              ),
            ],
          ),
        ),
      );
    }
    return ListTile(
      key: ValueKey(item.id),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(11)),
      contentPadding: const EdgeInsets.fromLTRB(10, 0, 18, 0),
      leading: Container(
        width: 48,
        height: 44,
        decoration: BoxDecoration(
          color: const Color(0xffe8edf1),
          borderRadius: BorderRadius.circular(9),
        ),
        child: ResourcePreview(
          library: widget.library,
          item: item,
          queue: queue,
        ),
      ),
      title: Text(
        alias ?? item.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(
          fontSize: 15,
          color: ink,
          fontWeight: FontWeight.w500,
        ),
      ),
      subtitle: Text(
        '${item.label}   ·   ${item.suffix}   ·   ${item.bytes}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 12, color: Color(0xff49627b)),
      ),
      onTap: () => details(item),
      trailing: favoriteButton(item),
    );
  }

  Widget empty() {
    final filtered = kind.isNotEmpty || favoritesOnly || text.isNotEmpty;
    final favorites = favoritesOnly && text.isEmpty && kind.isEmpty;
    final images = kind == 'image' && !favoritesOnly && text.isEmpty;
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              favorites
                  ? FLucideIcons.heart
                  : images
                  ? FLucideIcons.image
                  : filtered
                  ? FLucideIcons.search
                  : FLucideIcons.library,
              size: 32,
              color: slate,
            ),
            const SizedBox(height: 12),
            Text(
              favorites
                  ? '还没有收藏的资源'
                  : images
                  ? '还没有图片'
                  : filtered
                  ? '没有符合条件的资源。'
                  : '资源库还是空的',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            if (favorites)
              const Text('点击资源旁的爱心，方便下次找到它。', style: TextStyle(color: slate)),
            if (images)
              const Text(
                '可以从电脑导入 JPG 或 PNG 图片。',
                style: TextStyle(color: slate),
              ),
            if (filtered)
              TextButton(
                onPressed: () => filter(reset: true),
                child: const Text('清除筛选'),
              )
            else
              const Text('从上方导入文件，或把文件拖到此处。', style: TextStyle(color: slate)),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            focusSearch,
        if (query.text.isNotEmpty)
          const SingleActivator(LogicalKeyboardKey.escape): () {
            query.clear();
            filter();
          },
      },
      child: Focus(
        autofocus: true,
        child: DropTarget(
          onDragEntered: (_) => setState(() => hovering = !busy),
          onDragExited: (_) => setState(() => hovering = false),
          onDragDone: (drop) {
            setState(() => hovering = false);
            if (busy) {
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('正在导入其他文件。请等本次结束后再拖入。')),
              );
              return;
            }
            select(() async => drop.files.map((file) => file.path));
          },
          child: LayoutBuilder(
            builder: (context, bounds) {
              final wide = bounds.maxWidth >= 510;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  dropArea(wide),
                  if (error ?? session.failure case final message?)
                    Text(
                      message,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  const SizedBox(height: 12),
                  filters(wide),
                  SizedBox(
                    height: 40,
                    child: Row(
                      children: [
                        Text(
                          '${visible.length} 项资源',
                          style: const TextStyle(color: slate, fontSize: 13),
                        ),
                        const SizedBox(width: 6),
                        if (!busy && (results.isNotEmpty || session.stopped))
                          Expanded(
                            child: Align(
                              alignment: Alignment.centerRight,
                              child: TextButton(
                                onPressed: showResults,
                                child: Text(
                                  '${session.stopped ? "已停止 · " : ""}${session.success} / ${results.length} 项导入成功',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          )
                        else
                          const Spacer(),
                        Controls.action(
                          grid ? '切换到列表' : '切换到网格',
                          grid ? FLucideIcons.rows3 : FLucideIcons.layoutGrid,
                          () {
                            if (scroll.hasClients) scroll.jumpTo(0);
                            setState(() => grid = !grid);
                          },
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1, color: Colors.black12),
                  Expanded(
                    child: items == null
                        ? Center(
                            child: error == null
                                ? const SizedBox.shrink()
                                : TextButton(
                                    onPressed: reload,
                                    child: const Text('重试'),
                                  ),
                          )
                        : visible.isEmpty
                        ? empty()
                        : grid
                        ? GridView.builder(
                            controller: scroll,
                            padding: const EdgeInsets.fromLTRB(0, 10, 12, 10),
                            gridDelegate:
                                const SliverGridDelegateWithMaxCrossAxisExtent(
                                  maxCrossAxisExtent: 265,
                                  mainAxisExtent: 172,
                                  mainAxisSpacing: 12,
                                  crossAxisSpacing: 12,
                                ),
                            itemCount: visible.length,
                            itemBuilder: (_, index) => itemTile(visible[index]),
                          )
                        : ListView.builder(
                            controller: scroll,
                            itemCount: visible.length,
                            itemBuilder: (_, index) => itemTile(visible[index]),
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
}
