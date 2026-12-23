import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:deskora/library/store.dart';
import 'package:deskora/main.dart';
import 'package:deskora/shell/desktop.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final scale in [1.0, 2.0]) {
    for (final size in [
      const Size(780, 580),
      const Size(920, 620),
      const Size(1030, 640),
      const Size(1520, 980),
    ]) {
      testWidgets('三栏和全部页面可在 $size 和 $scale 倍字号下使用', (t) async {
        t.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
        t.view.devicePixelRatio = 1.5;
        t.view.physicalSize = size * 1.5;
        addTearDown(t.view.reset);
        late Library library;
        late Directory temp;
        await t.runAsync(() async {
          temp = await Directory.systemTemp.createTemp('deskora-layout-');
          library = await Library.open(temp);
        });
        addTearDown(() async {
          library.close();
          await temp.delete(recursive: true);
        });
        await t.pumpWidget(DeskoraApp.desktop(library: library));
        await t.pumpAndSettle();
        expect(
          MediaQuery.textScalerOf(
            t.element(find.byKey(const ValueKey('nav-scroll'))),
          ).scale(10),
          10 * scale,
        );
        Future<void> visit(Finder f) async {
          await t.ensureVisible(f);
          await t.pumpAndSettle();
          await t.tap(f);
          await t.pumpAndSettle();
          expect(t.takeException(), isNull);
        }

        for (final dialog in ['灵感模板', '我的皮肤']) {
          await visit(find.byKey(ValueKey(dialog)));
          expect(
            dialog == '灵感模板'
                ? find.byKey(const ValueKey('template-晴屿听潮'))
                : find.text('导入皮肤 · IMESKIN / 旧版 ZIP'),
            findsOneWidget,
          );
          await t.sendKeyEvent(LogicalKeyboardKey.escape);
          await t.pumpAndSettle();
          expect(find.text('输入法皮肤编辑器').hitTestable(), findsOneWidget);
        }
        for (final label in [
          '资源库',
          '我的收藏',
          '背景图库',
          '鼠标指针',
          '还原记录',
          '其他美化',
          '我的方案',
        ]) {
          await visit(find.byKey(ValueKey(label)));
          if (label == '资源库' && size.width == 920) {
            await visit(find.bySemanticsLabel('展开导航').first);
          }
          if (label == '其他美化') {
            for (final name in desktopPages.keys.skip(1)) {
              await visit(find.text(name).first);
            }
          }
        }
        await t.pumpWidget(const SizedBox());
      });
    }
  }
}
