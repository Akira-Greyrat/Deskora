import 'sounds/editor.dart';
import 'colors/editor.dart';
import 'wallpaper/editor.dart';
import 'icons/editor.dart';
import 'shell/desktop.dart';
import 'shell/window.dart';
import 'shell/scroll.dart';
import 'apply/runtime.dart';
import 'apply/history_view.dart';

import 'package:flutter/services.dart';

import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'cursor/grid.dart';
import 'library/location.dart';
import 'library/import_view.dart';
import 'library/store.dart';
import 'schemes/composer.dart';
import 'schemes/share_view.dart';

import 'shell/controls.dart';
import 'ime/editor.dart';
import 'shell/workspace.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Library? library;
  try {
    final appData = await getApplicationSupportDirectory();
    library = await Library.open(await libraryDirectory(appData));
  } on Exception catch (error) {
    debugPrint('资源库初始化失败：${error.runtimeType}');
  }
  runApp(DeskoraApp.desktop(library: library));
}

class DeskoraApp extends StatelessWidget {
  const DeskoraApp({super.key, this.home = const _PreviewPage()});
  DeskoraApp.desktop({
    super.key,
    required Library? library,
    ImportHandler? onBundle,
    ImportHandler? onCursor,
  }) : home = _PreviewPage(
         library: library,
         libraryEnabled: true,
         onBundle: onBundle,
         onCursor: onCursor,
       );

  final Widget home;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Deskora',
    scrollBehavior: const DesktopScrolling(),
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      fontFamily: 'Microsoft YaHei UI',
      colorScheme: ColorScheme.fromSeed(seedColor: ocean)
          .copyWith(primary: ocean, onSurface: ink),
    ),
    builder: (context, child) => FTheme(
      data: FThemeData(
        touch: false,
        colors: FColors.neutralLight.copyWith(primary: ocean, foreground: ink),
      ),
      child: DesktopWindow(child: child!),
    ),
    home: home,
  );
}

class _PreviewPage extends StatefulWidget {
  const _PreviewPage({
    this.library,
    this.libraryEnabled = false,
    this.onBundle,
    this.onCursor,
  });

  final Library? library;
  final bool libraryEnabled;
  final ImportHandler? onBundle, onCursor;
  @override
  State<_PreviewPage> createState() => _PreviewPageState();
}

class _PreviewPageState extends State<_PreviewPage> {
  String page = '输入法皮肤';
  CursorSet? importedCursor;
  final imports = ImportSession();
  final _searchFocus = FocusNode(debugLabel: '搜索资源');

  @override
  void dispose() {
    imports.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  static const libraryPages = {'资源库', '我的收藏', '背景图库'};

  static bool canNavigateAway(String label) =>
      desktopPages.containsKey(label) ||
      label == '我的方案' ||
      label == '其他美化' ||
      libraryPages.contains(label) ||
      label == '鼠标指针' ||
      label == '还原记录';

  bool opensPage(String label) =>
      canNavigateAway(label) || {'输入法皮肤', '我的皮肤', '灵感模板'}.contains(label);

  void navigate(String label) {
    if (opensPage(label)) {
      setState(() {
        if (page == '鼠标指针' && label != page) importedCursor = null;
        page = label == '其他美化' ? '壁纸' : label;
      });
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('“$label”尚未接入。')));
  }

  late final coordinator = widget.library == null
      ? null
      : desktopCoordinator(widget.library!);
  @override
  void initState() {
    super.initState();
    coordinator?.recoverable().then((ids) {
      if (mounted && ids.isNotEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('有 ${ids.length} 条变更尚未完成'),
            action: SnackBarAction(
              label: '查看还原记录',
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SecondaryPage(
                    child: Scaffold(
                      appBar: AppBar(title: const Text('还原记录')),
                      body: HistoryView(coordinator: coordinator!),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      }
    });
  }

  Widget libraryPage() {
    if (page == '还原记录') {
      return Workspace(
        title: page,
        active: page,
        onNavigate: navigate,
        settingsTitle: '还原帮助',
        settings: const SettingsPane([
          SettingGroup(
            '还原顺序',
            FLucideIcons.history,
            Text('请先还原同一目标的最新记录。外部修改默认保留，共享目标需所有来源都取消后才能还原。'),
          ),
        ]),
        child: coordinator == null
            ? const Center(child: Text('无法打开本地资源库。'))
            : HistoryView(coordinator: coordinator!),
      );
    }
    final library = widget.library;
    return Workspace(
      title: page,
      active: page,
      settingsTitle: '导入帮助',
      keyBindings: {
        if (library != null)
          const SingleActivator(LogicalKeyboardKey.keyF, control: true):
              _searchFocus.requestFocus,
      },
      settings: SettingsPane([
        SettingGroup(
          '支持格式',
          FLucideIcons.file,
          Text(
            [
              '图片 · JPG、JPEG、PNG',
              '鼠标指针 · CUR、ANI',
              '图标 · ICO',
              '声音 · WAV',
              '指针映射与压缩包 · INF、ZIP',
              '皮肤 · IMESKIN、旧版 ZIP',
              '方案包 · ZYSCHEME',
            ].join('\n'),
          ),
        ),
        const SettingGroup(
          '本地副本',
          FLucideIcons.hardDrive,
          Text('导入后可移走原文件。仍被方案版本或备份引用的资源会受到保留保护。'),
        ),
      ]),
      onNavigate: navigate,
      child: library == null
          ? const Center(child: Text('无法打开本地资源库。'))
          : ImportView(
              key: ValueKey(page),
              session: imports,
              searchNode: _searchFocus,
              library: library,
              initialFavoritesOnly: page == '我的收藏',
              initialKind: page == '背景图库' ? 'image' : null,
              onBundle: (file) async {
                if (p.extension(file.path).toLowerCase() == '.imeskin') {
                  return importSkin(file, library);
                }
                final handler = widget.onBundle;
                if (handler != null) return handler(file);
                final bundle = await importScheme(file, library);
                return ImportResult(
                  p.basename(file.path),
                  ImportStatus.success,
                  detail: '已存入「我的方案」 · ${bundle.name}',
                );
              },
              onCursor: (file) async {
                final ext = p.extension(file.path).toLowerCase();
                if (ext == '.zip') {
                  try {
                    return await importSkin(file, library);
                  } on FormatException {
                    // Ordinary cursor ZIPs have their own validated importer.
                  }
                }
                final handler = widget.onCursor;
                if (handler != null) return handler(file);
                if (ext == '.zip' || ext == '.inf') {
                  final draft = await importCursorSet(library, file.path);
                  if (mounted &&
                      libraryPages.contains(page) &&
                      imports.shouldOpen(file)) {
                    setState(() {
                      importedCursor = draft;
                      page = '鼠标指针';
                    });
                  }
                } else {
                  await library.ingest(file);
                }
                return ImportResult(
                  p.basename(file.path),
                  ImportStatus.success,
                  detail:
                      (ext == '.zip' || ext == '.inf') &&
                          !imports.shouldOpen(file)
                      ? '已导入指针素材，可在指针编辑器中分配角色。'
                      : null,
                );
              },
            ),
    );
  }

  @override
  Widget build(BuildContext context) => page == '我的方案' && coordinator != null
      ? ShareView(
          library: widget.library!,
          coordinator: coordinator!,
          onNavigate: navigate,
        )
      : page == "还原记录" || libraryPages.contains(page) || page == '我的方案'
      ? libraryPage()
      : page == '壁纸'
      ? WallpaperEditor(
          library: widget.library,
          coordinator: coordinator,
          onNavigate: navigate,
        )
      : page == '声音'
      ? SoundEditor(
          library: widget.library,
          coordinator: coordinator,
          onNavigate: navigate,
        )
      : page == '配色'
      ? ColorEditor(
          library: widget.library,
          coordinator: coordinator,
          onNavigate: navigate,
        )
      : page == '图标'
      ? IconEditor(
          library: widget.library,
          coordinator: coordinator,
          onNavigate: navigate,
        )
      : page == '鼠标指针'
      ? CursorEditor(
          library: widget.library,
          coordinator: coordinator,
          onNavigate: navigate,
          canNavigateAway: opensPage,
          initial: importedCursor,
        )
      : ImeEditor(
          library: widget.library,
          onNavigate: widget.libraryEnabled ? navigate : null,
          canNavigateAway: canNavigateAway,
          initialPage: page,
        );
}
