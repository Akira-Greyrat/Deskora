import 'dart:io';

import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'apply/runtime.dart';
import 'colors/editor.dart';
import 'cursor/grid.dart';
import 'icons/editor.dart';
import 'ime/editor.dart';
import 'library/location.dart';
import 'library/store.dart';
import 'schemes/share_view.dart';
import 'shell/desktop.dart';
import 'shell/preferences.dart';
import 'shell/scroll.dart';
import 'shell/window.dart';
import 'shell/workspace.dart';
import 'sounds/editor.dart';
import 'wallpaper/editor.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Library? library;
  File? prefs;
  try {
    final appData =
        portableSupportDirectory(Platform.resolvedExecutable) ??
        await getApplicationSupportDirectory();
    prefs = File(p.join(appData.path, "preferences.json"));
    library = await Library.open(await libraryDirectory(appData));
  } on Exception catch (error) {
    debugPrint('本地存储初始化失败：${error.runtimeType}');
  }
  final preferences = prefs == null
      ? (Preferences()..failed = true)
      : await Preferences.load(prefs, libraryPath: library?.assets.parent.path);
  runApp(
    DeskoraApp.desktop(
      library: library,
      preferences: preferences,
      startWithCursors: true,
    ),
  );
}

class DeskoraApp extends StatefulWidget {
  const DeskoraApp({
    super.key,
    this.home = const _PreviewPage(),
    this.preferences,
  });
  DeskoraApp.desktop({
    super.key,
    required Library? library,
    bool startWithCursors = false,
    this.preferences,
  }) : home = _PreviewPage(
         library: library,
         libraryEnabled: true,
         initialPage:
             preferences?.get(Preference.start) ??
             (startWithCursors ? '鼠标指针' : '输入法皮肤'),
       );

  final Widget home;
  final Preferences? preferences;

  @override
  State<DeskoraApp> createState() => _DeskoraAppState();
}

class _DeskoraAppState extends State<DeskoraApp> {
  late final preferences = widget.preferences ?? Preferences();
  static const family = 'Microsoft YaHei UI';
  static const shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(6)),
  );
  static const button = ButtonStyle(
    textStyle: WidgetStatePropertyAll(
      TextStyle(
        fontFamily: family,
        fontSize: 14,
        fontWeight: FontWeight.normal,
      ),
    ),
    shape: WidgetStatePropertyAll(shape),
    elevation: WidgetStatePropertyAll(0),
  );

  Color _parseAccent(String value, DeskoraPalette palette) {
    if (value == 'auto' || !value.startsWith('#')) return palette.accent;
    try {
      return Color(int.parse('FF${value.substring(1)}', radix: 16));
    } on FormatException {
      return palette.accent;
    }
  }

  @override
  Widget build(BuildContext context) => PreferenceScope(
    preferences: preferences,
    child: Builder(
      builder: (context) {
        final prefs = PreferenceScope.of(context)!;
        final id = prefs.get(Preference.theme);
        final systemDark =
            MediaQuery.platformBrightnessOf(context) == Brightness.dark;
        final palette = DeskoraPalette.byId(
          id == 'system' ? (systemDark ? 'charcoal' : 'paper') : id,
        );
        var accent = _parseAccent(prefs.get(Preference.accent), palette);
        // Keep accent text legible when a custom accent crosses light/dark themes.
        double contrast(Color a, Color b) {
          final x = a.computeLuminance() + .05, y = b.computeLuminance() + .05;
          return x > y ? x / y : y / x;
        }

        final chosen = accent;
        for (
          var i = 1;
          i <= 10 && contrast(accent, palette.surface) < 3.5;
          i++
        ) {
          accent = Color.lerp(chosen, palette.text, i / 10)!;
        }
        final foreground = accent.computeLuminance() > .179
            ? Colors.black
            : Colors.white;
        final base = palette.dark ? FColors.neutralDark : FColors.neutralLight;
        final colors = base.copyWith(
          background: palette.background,
          foreground: palette.text,
          primary: accent,
          primaryForeground: foreground,
          secondary: palette.muted,
          secondaryForeground: palette.text,
          muted: palette.surface,
          mutedForeground: palette.muted,
          card: palette.surface,
          border: palette.line,
        );
        final type = FTypeface.inherit(
          colors: colors,
          touch: false,
          fontFamily: family,
        );
        final typography = FTypography(display: type, body: type);
        final controls = FThemeData(
          touch: false,
          colors: colors,
          typography: typography,
          style: FStyle.inherit(
            colors: colors,
            typography: typography,
            touch: false,
          ).copyWith(borderRadius: const FBorderRadius().scale(.6)),
        );
        final scheme =
            ColorScheme.fromSeed(
              seedColor: accent,
              brightness: palette.dark ? Brightness.dark : Brightness.light,
            ).copyWith(
              primary: accent,
              onPrimary: foreground,
              surface: palette.surface,
              surfaceContainerHighest: palette.background,
              onSurface: palette.text,
              onSurfaceVariant: palette.muted,
              outline: palette.line,
              outlineVariant: palette.line,
            );
        return MaterialApp(
          title: 'Deskora',
          scrollBehavior: const DesktopScrolling(),
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            brightness: palette.dark ? Brightness.dark : Brightness.light,
            scaffoldBackgroundColor: palette.background,
            fontFamily: family,
            splashFactory: NoSplash.splashFactory,
            textButtonTheme: const TextButtonThemeData(style: button),
            outlinedButtonTheme: const OutlinedButtonThemeData(style: button),
            filledButtonTheme: const FilledButtonThemeData(style: button),
            iconButtonTheme: const IconButtonThemeData(
              style: ButtonStyle(shape: WidgetStatePropertyAll(shape)),
            ),
            listTileTheme: ListTileThemeData(
              shape: shape,
              dense: true,
              titleTextStyle: TextStyle(
                fontFamily: family,
                fontSize: 14,
                color: palette.text,
              ),
            ),
            dividerTheme: DividerThemeData(color: palette.line, thickness: 1),
            colorScheme: scheme,
          ),
          builder: (context, child) {
            final reduce = PreferenceScope.of(context)!.get(Preference.motion);
            final media = MediaQuery.of(context);
            return MediaQuery(
              data: media.copyWith(
                disableAnimations: media.disableAnimations || reduce,
              ),
              child: FTheme(
                data: controls,
                child: DesktopWindow(child: child!),
              ),
            );
          },
          home: widget.home,
        );
      },
    ),
  );
}

class _PreviewPage extends StatefulWidget {
  const _PreviewPage({
    this.library,
    this.libraryEnabled = false,
    this.initialPage = '输入法皮肤',
  });

  final Library? library;
  final bool libraryEnabled;
  final String initialPage;
  @override
  State<_PreviewPage> createState() => _PreviewPageState();
}

class _PreviewPageState extends State<_PreviewPage> {
  late String page = widget.initialPage;
  static bool canNavigateAway(String label) =>
      desktopPages.containsKey(label) ||
      const {'我的方案', '鼠标指针', '桌面背景'}.contains(label);
  void navigate(String label) => setState(() {
    page = label == '桌面背景' ? '壁纸' : label;
  });

  late final coordinator = widget.library == null
      ? null
      : desktopCoordinator(widget.library!);
  late final pointerControl = widget.library == null
      ? null
      : cursorCoordinator(widget.library!);
  @override
  Widget build(BuildContext context) => page == '我的方案' && coordinator != null
      ? ShareView(
          library: widget.library!,
          coordinator: coordinator!,
          onNavigate: navigate,
        )
      : page == '我的方案'
      ? Workspace(
          title: '我的方案',
          active: '我的方案',
          onNavigate: navigate,
          settings: const SettingsPane([]),
          child: const Center(child: Text('无法打开本地数据。')),
        )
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
          coordinator: pointerControl,
          onNavigate: navigate,
        )
      : ImeEditor(
          library: widget.library,
          onNavigate: widget.libraryEnabled ? navigate : null,
          canNavigateAway: canNavigateAway,
          initialPage: page,
        );
}
