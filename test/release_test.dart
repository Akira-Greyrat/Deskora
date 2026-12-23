import 'package:flutter_test/flutter_test.dart';

import '../tool/release_gate.dart';

void main() {
  const all = {'cursor', 'ime', 'wallpaper', 'icons', 'colors', 'sounds'};
  test('不同构建的通过项不可拼凑', () {
    expect(
      releaseReady({
        'A': {'cursor', 'ime'},
        'B': {'wallpaper', 'icons', 'colors', 'sounds'},
      }),
      false,
    );
    expect(releaseReady({'A': all}), true);
  });
  test('未登记构建号、缺项或只凑够数量时不可发布', () {
    expect(releaseReady({}), false);
    expect(releaseReady({' ': all}), false);
    for (final module in all) {
      expect(
        releaseReady({
          'A': {...all, 'other'}..remove(module),
        }),
        false,
      );
    }
  });
}
