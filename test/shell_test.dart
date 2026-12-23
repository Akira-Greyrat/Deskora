import 'dart:io';

import 'package:deskora/shell/preferences.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:deskora/shell/workspace.dart';
import 'package:deskora/shell/window.dart';
import 'package:deskora/shell/controls.dart';

import 'package:deskora/main.dart';

void main() {
  test('偏好按用户保存，无效配置回到默认值', () async {
    final folder = await Directory.systemTemp.createTemp('deskora-prefs');
    addTearDown(() => folder.delete(recursive: true));
    final file = File('${folder.path}/preferences.json');
    await file.writeAsString('{"rail":9,"grain":"false"}');
    final prefs = await Preferences.load(file);
    expect(prefs.get(Preference.rail), 0);
    expect(prefs.get(Preference.grain), isTrue);
    prefs.set(Preference.theme, 'tsuki');
    prefs.set(Preference.accent, '#087664');
    prefs.set(Preference.grain, false);
    prefs.set(Preference.start, '壁纸');
    prefs.set(Preference.layout, 1);
    await prefs.saved;
    final next = await Preferences.load(file);
    expect(next.get(Preference.theme), 'tsuki');
    expect(next.get(Preference.accent), '#087664');
    expect(next.get(Preference.grain), isFalse);
    expect(next.get(Preference.start), '壁纸');
    expect(next.get(Preference.layout), 1);
  });

  testWidgets('偏好页保留草稿，关闭侧栏时内容占满窗口', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final prefs = Preferences();
    await tester.pumpWidget(
      DeskoraApp(
        preferences: prefs,
        home: const Workspace(settings: Text('设置内容'), child: TextField()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '草稿文字');
    final start = tester.getSize(find.byType(TextField)).width;
    await tester.tap(find.bySemanticsLabel('收起设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final halfway = tester.getSize(find.byType(TextField)).width;
    expect(halfway, greaterThan(start));
    await tester.pumpAndSettle();
    expect(
      tester.getSize(find.byType(TextField)).width,
      closeTo(start + 320, 1),
    );
    expect(find.text('设置内容'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('偏好设置')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('prefs-1')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('theme-blue-hour')));
    await tester.pumpAndSettle();
    expect(prefs.get(Preference.theme), 'blue-hour');
    expect(
      Theme.of(tester.element(find.text('主题'))).brightness,
      Brightness.dark,
    );
    expect(find.text('草稿文字'), findsNothing);
    prefs.set(Preference.panel, 2);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('设置内容'), findsOneWidget);
    expect(find.text('草稿文字'), findsOneWidget);
  });

  testWidgets('应用配色只改变内容，毛玻璃和窗口控件跟随系统明暗', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final platform = tester.binding.platformDispatcher;
    addTearDown(platform.clearPlatformBrightnessTestValue);
    final prefs = Preferences();
    await tester.pumpWidget(
      DeskoraApp(
        preferences: prefs,
        home: const Workspace(settings: Text('设置'), child: Text('编辑区')),
      ),
    );
    Color tint() => tester
        .widget<ColoredBox>(find.byKey(const ValueKey('window-glass')))
        .color;
    Color? iconColor(String label) => IconTheme.of(
      tester.element(
        find.byWidgetPredicate((w) => w is Icon && w.semanticLabel == label),
      ),
    ).color;
    for (final brightness in Brightness.values) {
      platform.platformBrightnessTestValue = brightness;
      prefs.set(Preference.theme, 'paper');
      prefs.set(Preference.accent, 'auto');
      await tester.pumpAndSettle();
      final initial = tint();
      expect(initial.a, closeTo(.12, .001));
      final menu = iconColor('收起导航');
      final caption = iconColor('最小化');
      expect(menu, caption);
      expect(
        menu!.computeLuminance(),
        brightness == Brightness.dark ? greaterThan(.5) : lessThan(.5),
      );
      prefs.set(Preference.theme, 'charcoal');
      prefs.set(Preference.accent, '#e64a4f');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(tint(), initial);
      await tester.pumpAndSettle();
      expect(
        Theme.of(tester.element(find.text('编辑区'))).brightness,
        Brightness.dark,
      );
      expect(tint(), initial);
      expect(iconColor('收起导航'), menu);
      expect(iconColor('最小化'), caption);
    }
  });

  testWidgets('内容滚动条悬停显示，窄滑块外侧也可拖动', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      DeskoraApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 400,
            child: ListView.builder(
              controller: controller,
              itemCount: 100,
              itemExtent: 40,
              itemBuilder: (_, i) => Text('第 $i 行'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final bar = find.byWidgetPredicate((w) => w is RawScrollbar);
    expect(tester.widget<RawScrollbar>(bar).thumbVisibility, isNull);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(620, 200));
    await mouse.moveTo(const Offset(180, 100));
    await tester.pumpAndSettle();
    expect(tester.widget<RawScrollbar>(bar).thumbVisibility, isTrue);
    expect(tester.widget<RawScrollbar>(bar).thickness, 12);
    await mouse.moveTo(const Offset(389, 20));
    await mouse.down(const Offset(389, 20));
    await tester.pump();
    await mouse.moveTo(const Offset(389, 60));
    await tester.pump();
    await mouse.moveTo(const Offset(389, 130));
    await mouse.up();
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));
    await mouse.moveTo(const Offset(620, 200));
    await tester.pumpAndSettle();
    expect(tester.widget<RawScrollbar>(bar).thumbVisibility, isNull);
    await mouse.removePointer();
  });

  testWidgets('标题栏按钮、固定图标位置及导航滚动', (tester) async {
    tester.view.physicalSize = const Size(1450, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      const DeskoraApp(
        home: Workspace(settings: Text('属性'), child: Text('草稿')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Deskora'), findsNothing);
    expect(find.bySemanticsLabel('最小化'), findsOneWidget);
    final panel = tester.getRect(find.bySemanticsLabel('收起设置'));
    final minimize = tester.getRect(find.bySemanticsLabel('最小化'));
    expect(panel.center.dy, closeTo(minimize.center.dy, 1));
    expect(minimize.left - panel.right, inInclusiveRange(0, 6));
    final nav = find.byKey(const ValueKey('nav-scroll'));
    expect(
      find.descendant(
        of: nav,
        matching: find.byWidgetPredicate((w) => w is RawScrollbar),
      ),
      findsNothing,
    );
    final icons = find.descendant(
      of: nav,
      matching: find.byWidgetPredicate((w) => w is Icon && w.size == 19),
    );
    expect(icons, findsNWidgets(4));
    final positions = [
      for (final i in [0, 1, 2, 3]) tester.getCenter(icons.at(i)),
    ];
    final left = tester.getCenter(find.bySemanticsLabel('收起导航')).dx;
    for (final point in positions) {
      expect(point.dx, left);
    }
    final title = find.text('输入法皮肤编辑器');
    final start = tester.getTopLeft(title).dx;
    await tester.tap(find.bySemanticsLabel('收起导航'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    final halfway = tester.getTopLeft(title).dx;
    expect(halfway, lessThan(start));
    for (int j = 0; j < positions.length; j++) {
      expect(tester.getCenter(icons.at([0, 1, 2, 3][j])), positions[j]);
    }
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(title).dx, lessThan(halfway));
    expect(tester.getCenter(icons.first), positions.first);
    await tester.drag(nav, const Offset(0, -130));
    await tester.pumpAndSettle();
    expect(tester.getCenter(icons.first).dy, equals(positions.first.dy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('窗口控制和双击通过宿主处理', (tester) async {
    const channel = MethodChannel('deskora/window');
    final messenger = tester.binding.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(const DeskoraApp());
    await tester.pumpAndSettle();
    for (final label in ['最小化', '最大化', '关闭窗口']) {
      await tester.tap(find.bySemanticsLabel(label));
      await tester.pump();
    }
    final drag = find.byKey(const ValueKey('window-drag'));
    await tester.tap(drag);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(drag);
    await tester.pumpAndSettle();
    expect(calls, ['getAppIcon', 'minimize', 'toggle', 'close', 'toggle']);
  });

  testWidgets('图标默认为暖瓷白，可切换并记住选择，保存失败保留原图标', (tester) async {
    const channel = MethodChannel('deskora/window');
    final messenger = tester.binding.defaultBinaryMessenger;
    int? saved;
    bool failWrite = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getAppIcon') return saved;
      if (call.method == 'setAppIcon') {
        if (failWrite) throw PlatformException(code: 'icon_unavailable');
        saved = call.arguments as int;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Future<void> launch() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        const DeskoraApp(
          home: Workspace(settings: Text('侧栏'), child: Text('工作区')),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('偏好设置')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('prefs-5')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('icon-1')).hitTestable(),
        findsOneWidget,
      );
      for (final choice in DeskoraIcon.values) {
        expect(find.text(choice.label), findsOneWidget);
      }
      expect(find.text('纸张纹理'), findsOneWidget);
    }

    DeskoraIcon selected() =>
        tester.widget<AppIconScope>(find.byType(AppIconScope)).icon;
    Future<void> pick(int id) async {
      await tester.tap(find.byKey(ValueKey('icon-$id')));
      await tester.pumpAndSettle();
    }

    await launch();
    expect(selected(), DeskoraIcon.porcelain);
    expect(saved, isNull);
    await pick(1);
    expect(selected(), DeskoraIcon.graphite);
    expect(saved, 1);
    await pick(3);
    expect(selected(), DeskoraIcon.cobalt);
    expect(saved, 3);
    await launch();
    expect(selected(), DeskoraIcon.cobalt);
    failWrite = true;
    await pick(7);
    expect(find.textContaining('无法保存图标'), findsOneWidget);
    expect(selected(), DeskoraIcon.cobalt);
    failWrite = false;
    await pick(7);
    expect(selected(), DeskoraIcon.porcelain);
    expect(saved, 7);
    saved = 8;
    await launch();
    expect(selected(), DeskoraIcon.porcelain);
  });

  test('R1 宽度边界', () {
    expect(
      [1030, 1029, 880, 879].map((w) => PaneState.forWidth(w.toDouble()).rail),
      [false, true, true, true],
    );
    expect(PaneState.forWidth(880).overlay, isFalse);
    expect(PaneState.forWidth(879).overlay, isTrue);
  });
  testWidgets('先收导航再专注，Esc 恢复原状和键盘焦点', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const DeskoraApp());
    Future<void> press(String label) async {
      await tester.tap(find.bySemanticsLabel(label).first);
      await tester.pumpAndSettle();
    }

    await press('收起导航');
    await press('专注预览');

    expect(find.text('皮肤设置'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('展开导航'), findsOneWidget);
    expect(find.text('皮肤设置'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, '专注预览');
    await press('收起设置');
    expect(find.text('皮肤设置'), findsNothing);
    await press('展开设置');
    expect(find.text('皮肤设置'), findsOneWidget);
  });

  testWidgets('方向键移动焦点，回车激活导航', (tester) async {
    await tester.pumpWidget(const DeskoraApp());
    await tester.pumpAndSettle();
    final item = find.byKey(const ValueKey('输入法皮肤'));
    tester.widget<TextButton>(item).focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextButton>(find.byKey(const ValueKey('桌面背景')))
          .focusNode!
          .hasFocus,
      isTrue,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.textContaining('尚未接入'), findsOneWidget);
  });

  for (final scale in [1.0, 1.25, 1.5, 2.0]) {
    testWidgets('长中文名及浮层 ${scale * 100}%', (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = scale;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        DeskoraApp(
          home: Workspace(
            title: '海岸' * 100,

            settings: const Text('设置内容'),
            child: const Text('草稿'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('草稿'), findsOneWidget);
      if (1440 / scale < 880) {
        await tester.tap(find.bySemanticsLabel('展开设置'));
        await tester.pumpAndSettle();
        expect(find.text('设置内容'), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('设置内容'), findsNothing);
      }
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('隐藏栏不可聚焦，浮层隔离 Tab 并返回标题栏按钮', (tester) async {
    final draft = FocusNode();
    final setting = FocusNode();
    addTearDown(draft.dispose);
    addTearDown(setting.dispose);
    await tester.pumpWidget(
      DeskoraApp(
        home: Workspace(
          settings: SettingsPane([
            SettingGroup(
              '配色',
              Icons.palette,
              TextButton(
                focusNode: setting,
                onPressed: () {},
                child: const Text('选择颜色'),
              ),
            ),
          ]),
          child: TextButton(
            focusNode: draft,
            onPressed: () {},
            child: const Text('草稿'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final nav = tester
        .widget<TextButton>(find.byKey(const ValueKey('输入法皮肤')))
        .focusNode!;
    expect(setting.canRequestFocus, isFalse);
    await tester.tap(find.bySemanticsLabel('展开设置'));
    await tester.pumpAndSettle();
    expect(nav.canRequestFocus, isFalse);
    expect(draft.canRequestFocus, isFalse);
    expect(setting.canRequestFocus, isTrue);
    for (var i = 0; i < 6; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('settings-panel')),
          matching: find.byElementPredicate(
            (element) => element == FocusManager.instance.primaryFocus!.context,
          ),
        ),
        findsOneWidget,
      );
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, '右侧设置栏');
    expect(draft.canRequestFocus, isTrue);
    await tester.tap(find.bySemanticsLabel('专注预览'));
    await tester.pumpAndSettle();
    expect(nav.canRequestFocus, isFalse);
    expect(setting.canRequestFocus, isFalse);
    expect(draft.canRequestFocus, isTrue);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
  });
}
