import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

class DeskoraPalette {
  const DeskoraPalette({
    required this.id,
    required this.label,
    required this.background,
    required this.surface,
    required this.text,
    required this.muted,
    required this.accent,
    required this.line,
    this.dark = false,
  });

  final String id, label;
  final Color background, surface, text, muted, accent, line;
  final bool dark;

  static const values = <DeskoraPalette>[
    DeskoraPalette(
      id: 'paper',
      label: 'Paper · 暖白',
      background: Color(0xfff5f5f1),
      surface: Color(0xffffffff),
      text: Color(0xff202c35),
      muted: Color(0xff65717b),
      accent: Color(0xff356d8b),
      line: Color(0xffdedfd9),
    ),
    DeskoraPalette(
      id: 'charcoal',
      label: 'Charcoal · 柔黑',
      dark: true,
      background: Color(0xff1c1d20),
      surface: Color(0xff26282c),
      text: Color(0xffeeeae3),
      muted: Color(0xffb1b0ad),
      accent: Color(0xffc9b18b),
      line: Color(0xff45474c),
    ),
    DeskoraPalette(
      id: 'blue-hour',
      label: 'Blue Hour · 蓝调',
      dark: true,
      background: Color(0xff192630),
      surface: Color(0xff233540),
      text: Color(0xffe5eceb),
      muted: Color(0xffa8bbc3),
      accent: Color(0xff97c8cf),
      line: Color(0xff405760),
    ),
    DeskoraPalette(
      id: 'haru-hisagi',
      label: 'Haru Hisagi · 樱色',
      background: Color(0xffe9ded8),
      surface: Color(0xffd8c5c2),
      text: Color(0xff302d34),
      muted: Color(0xff5f5558),
      accent: Color(0xff873b53),
      line: Color(0xffa8908d),
    ),
    DeskoraPalette(
      id: 'manuscript',
      label: 'Manuscript · 原稿',
      background: Color(0xffdfd7d2),
      surface: Color(0xffebe4e0),
      text: Color(0xff24272c),
      muted: Color(0xff665c5d),
      accent: Color(0xff8e4c5c),
      line: Color(0xffb7a8a4),
    ),
    DeskoraPalette(
      id: 'tsuki',
      label: 'Tsuki · 月色',
      dark: true,
      background: Color(0xff0e1d42),
      surface: Color(0xff152857),
      text: Color(0xfff4ecd4),
      muted: Color(0xff9ab2db),
      accent: Color(0xfff3e4a2),
      line: Color(0xff25407d),
    ),
    DeskoraPalette(
      id: 'makeinu',
      label: 'Makeinu · 麦茶',
      background: Color(0xfff2ece2),
      surface: Color(0xffe8dfd1),
      text: Color(0xff231c17),
      muted: Color(0xff6e6054),
      accent: Color(0xffa66336),
      line: Color(0xffd6c8b6),
    ),
    DeskoraPalette(
      id: 'toubou',
      label: 'Toubou · 夜樱',
      dark: true,
      background: Color(0xff101023),
      surface: Color(0xff1b1b38),
      text: Color(0xfff6f1ed),
      muted: Color(0xffb5b5d5),
      accent: Color(0xffff526e),
      line: Color(0xff404065),
    ),
  ];

  static DeskoraPalette byId(String id) => values.firstWhere(
    (palette) => palette.id == id,
    orElse: () => values.first,
  );
}

class Preference<T extends Object> {
  const Preference(
    this.key,
    this.label,
    this.initial, [
    this.options = const <String, Never>{},
  ]);
  final String key, label;
  final T initial;
  final Map<String, T> options;

  static const start = Preference('start', '启动页面', '鼠标指针', {
    '鼠标指针': '鼠标指针',
    '输入法皮肤': '输入法皮肤',
    '桌面背景': '壁纸',
    '我的方案': '我的方案',
  });
  static const theme = Preference('theme', '主题', 'system', {
    '跟随系统': 'system',
    'Paper · 暖白': 'paper',
    'Charcoal · 柔黑': 'charcoal',
    'Blue Hour · 蓝调': 'blue-hour',
    'Haru Hisagi · 樱色': 'haru-hisagi',
    'Manuscript · 原稿': 'manuscript',
    'Tsuki · 月色': 'tsuki',
    'Makeinu · 麦茶': 'makeinu',
    'Toubou · 夜樱': 'toubou',
  });
  static const accent = Preference('accent', '主题色', 'auto', {
    '跟随主题': 'auto',
    '海蓝': '#356d8b',
    '青绿': '#087664',
    '珊瑚': '#e64a4f',
    '琥珀': '#c9b18b',
  });
  static const rail = Preference('rail', '左侧导航', 0, {
    '自动适应': 0,
    '仅显示图标': 1,
    '展开导航': 2,
  });
  static const panel = Preference('panel', '右侧设置栏', 0, {
    '自动适应': 0,
    '默认收起': 1,
    '默认展开': 2,
  });
  static const grain = Preference('grain', '纸张纹理', true);
  static const motion = Preference('motion', '减少界面动画', false);
  static const tips = Preference('tips', '显示按钮提示', true);
  static const layout = Preference('layout', '套件视图', 2, {
    '列表': 0,
    '卡片': 1,
    '封面': 2,
  });
  static const sort = Preference('sort', '套件排序', false, {
    '最新导入': false,
    '名称排序': true,
  });
  static const pause = Preference('pause', '暂停动态指针', false);
  static const hotspots = Preference('hotspots', '显示指针热点', false);
}

class Preferences extends ChangeNotifier {
  Preferences({this.file, this.libraryPath});
  final File? file;
  final String? libraryPath;
  final _values = <String, dynamic>{};
  bool failed = false;
  Future<void> _writes = Future.value();
  Future<void> get saved => _writes;

  static Future<Preferences> load(File file, {String? libraryPath}) async {
    final prefs = Preferences(file: file, libraryPath: libraryPath);
    try {
      if (await file.exists()) {
        final data = jsonDecode(await file.readAsString());
        if (data is Map<String, dynamic>) prefs._values.addAll(data);
      }
    } on FormatException {
      // Ignore malformed preferences without preventing startup.
    } on FileSystemException {
      prefs.failed = true;
    }
    return prefs;
  }

  T get<T extends Object>(Preference<T> pref) {
    final value = _values[pref.key];
    return value is T &&
            (pref.options.isEmpty || pref.options.containsValue(value))
        ? value
        : pref.initial;
  }

  void set<T extends Object>(Preference<T> pref, T value) {
    if (pref.options.isNotEmpty && !pref.options.containsValue(value)) return;
    _values[pref.key] = value;
    notifyListeners();
    final target = file;
    if (target == null) return;
    _writes = _writes.then((_) async {
      final temp = File('${target.path}.tmp');
      try {
        await target.parent.create(recursive: true);
        await temp.writeAsString(jsonEncode(_values), flush: true);
        await temp.rename(target.path);
        if (!failed) return;
        failed = false;
      } on FileSystemException {
        failed = true;
      }
      notifyListeners();
    });
  }
}

class PreferenceScope extends InheritedNotifier<Preferences> {
  const PreferenceScope({
    super.key,
    required Preferences preferences,
    required super.child,
  }) : super(notifier: preferences);
  static Preferences? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PreferenceScope>()?.notifier;
}
