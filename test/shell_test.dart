import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:deskora/shell/workspace.dart';
import 'package:deskora/shell/controls.dart';

import 'package:deskora/main.dart';

void main() {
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
    final positions = [
      for (final i in [0, 1, 2, 5, 8]) tester.getCenter(icons.at(i)),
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
    for (int j = 0; j < 5; j++) {
      expect(tester.getCenter(icons.at([0, 1, 2, 5, 8][j])), positions[j]);
    }
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(title).dx, lessThan(halfway));
    expect(tester.getCenter(icons.first), positions.first);
    await tester.drag(nav, const Offset(0, -130));
    await tester.pumpAndSettle();
    expect(tester.getCenter(icons.first).dy, lessThan(positions.first.dy));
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
    expect(calls, ['minimize', 'toggle', 'close', 'toggle']);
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
    await press('文字配色');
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
          .widget<TextButton>(find.byKey(const ValueKey('我的皮肤')))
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
  testWidgets('隐藏栏不可聚焦，浮层隔离 Tab 并返回快捷按钮', (tester) async {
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
    await tester.tap(find.bySemanticsLabel('配色'));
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
    expect(FocusManager.instance.primaryFocus?.debugLabel, '配色');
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
