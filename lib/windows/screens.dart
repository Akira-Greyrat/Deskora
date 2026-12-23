import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart' show using;
import 'package:win32/win32.dart';

/// Query identities and geometry only. Never infer a match from the ordinal.
Map<String, String> connectedScreens() {
  final screens = <String, String>{};
  if (!Platform.isWindows) return screens;
  try {
    using((arena) {
      final desktop = createInstance<IDesktopWallpaper>(DesktopWallpaper);
      try {
        final count = desktop.getMonitorDevicePathCount();
        for (var i = 0; i < count; i++) {
          final ptr = desktop.getMonitorDevicePathAt(i);
          if (ptr == nullptr) continue;
          try {
            final id = ptr.toDartString();
            final rect = desktop.getMonitorRECT(arena.pcwstr(id));
            try {
              final width = rect.ref.right - rect.ref.left,
                  height = rect.ref.bottom - rect.ref.top;
              if (width > 0 && height > 0 && id.isNotEmpty) {
                screens[id] =
                    '显示器 ${i + 1} · $width × $height  (${rect.ref.left}, ${rect.ref.top})';
              }
            } finally {
              free(rect);
            }
          } finally {
            CoTaskMemFree(ptr.cast());
          }
        }
      } finally {
        desktop.release();
      }
    });
  } catch (_) {
    return {};
  }
  return screens;
}
