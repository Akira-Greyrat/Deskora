import 'dart:io';

import '../sounds/module.dart';
import '../windows/sounds_host.dart';
import '../colors/module.dart';
import '../windows/colors_host.dart';
import '../wallpaper/module.dart';
import '../icons/module.dart';
import '../windows/icons_host.dart';
import '../windows/wallpaper_host.dart';
import '../cursor/cursor_module.dart';
import '../ime/ime_module.dart';
import '../windows/text_input_host.dart';
import '../library/store.dart';
import '../windows/capabilities.dart';
import '../windows/cursor_host.dart';
import 'coordinator.dart';
import 'journal.dart';
import 'module.dart';

typedef Registration = ({
  Module Function() module,
  PlatformAdapter adapter,
  bool Function(Target) accepts,
});

List<Registration> desktopModules(
  Library library, {
  bool Function()? canWriteCursor,
  bool Function()? canWriteWallpaper,
  bool Function()? canWriteIcons,
  bool Function()? canWriteColors,
  bool Function()? canWriteSounds,
}) {
  final cursor = CursorHost(
    library,
    WindowsCursorSettings(canWriteCursor ?? () => false),
  );
  final wallpaper = WallpaperHost(
    library,
    WindowsWallpaperSettings(canWriteWallpaper ?? () => false),
  );
  final icons = IconsHost(
    library,
    WindowsIconSettings(canWriteIcons ?? () => false),
  );
  final colors = ColorsHost(
    WindowsColorSettings(canWriteColors ?? () => false),
  );
  final sounds = SoundsHost(
    library,
    WindowsSoundSettings(canWriteSounds ?? () => false),
  );
  return [
    (module: SoundModule.new, adapter: sounds, accepts: sounds.accepts),
    (module: ColorModule.new, adapter: colors, accepts: colors.accepts),
    (
      module: WallpaperModule.new,
      adapter: wallpaper,
      accepts: wallpaper.accepts,
    ),
    (module: IconModule.new, adapter: icons, accepts: icons.accepts),
    (module: ImeModule.new, adapter: TextInputHost(), accepts: (t) => false),
    (module: CursorModule.new, adapter: cursor, accepts: cursor.accepts),
  ];
}

// Direct, user-initiated pointer changes only. Imported desktop bundles
// keep the normal platform restrictions for every module.
Coordinator cursorCoordinator(Library library) {
  final adapter = CursorHost(
    library,
    WindowsCursorSettings(() => Platform.isWindows),
  );
  return Coordinator(
    Journal(
      library,
      Host(
        platform: adapter,
        library: library,
        modules: {CursorModule.moduleId: CursorModule.new},
        restrictModule: (id) =>
            Platform.isWindows && id == CursorModule.moduleId
            ? null
            : ManualReason.unsupported,
        restrictTarget: (target) =>
            adapter.accepts(target) ? null : ManualReason.unsupported,
      ),
    ),
  );
}

Coordinator desktopCoordinator(Library library) {
  Host? host;
  final entries = desktopModules(
    library,
    canWriteSounds: () =>
        host?.restrictModule?.call('sounds') == null &&
        host?.capabilities.contains(SoundModule.capability) == true,
    canWriteColors: () =>
        host?.restrictModule?.call('colors') == null &&
        host != null &&
        ColorModule().detect(host) == Support.exact,
    canWriteWallpaper: () =>
        host?.restrictModule?.call(WallpaperModule.moduleId) == null &&
        host != null,
    canWriteCursor: () =>
        host?.restrictModule?.call(CursorModule.moduleId) == null &&
        host != null,
    canWriteIcons: () =>
        host?.restrictModule?.call(IconModule.moduleId) == null &&
        host?.capabilities.contains(IconModule.capability) == true,
  );
  host = windowsHost(
    library: library,
    platform: AdapterRegistry(entries),
    modules: {for (final entry in entries) entry.module().id: entry.module},
  );
  return Coordinator(Journal(library, host));
}

class AdapterRegistry implements PlatformAdapter {
  AdapterRegistry(this.entries);
  final List<Registration> entries;
  PlatformAdapter _for(Target t) =>
      entries.singleWhere((e) => e.accepts(t)).adapter;
  @override
  Future<Snap> capture(Target target) => _for(target).capture(target);
  @override
  Future<void> write(Target target) => _for(target).write(target);
  @override
  Future<bool> verify(Target target) => _for(target).verify(target);
  @override
  Future<void> restore(Target target, Snap before) =>
      _for(target).restore(target, before);
}
