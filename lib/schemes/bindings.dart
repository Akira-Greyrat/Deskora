import 'dart:io';

import 'package:path/path.dart' as p;

import '../apply/module.dart';
import '../apply/planner.dart';
import '../icons/module.dart';
import '../library/store.dart';
import '../packages/format.dart';

export '../windows/screens.dart' show connectedScreens;

class LocalBindings {
  const LocalBindings(this.library);
  final Library library;
  Future<Map<String, String>> read(int version) async =>
      library.readBindings(version);
  Future<void> save(int version, Map<String, String> bindings) async =>
      library.writeBindings(version, bindings);
}

List<String> bindingSlots(Map<String, Map<String, Object?>> modules) => [
  if (modules['wallpaper']?['images'] case final Map images)
    ...images.keys.cast<String>(),
  if (modules['icons']?['targets'] case final Map targets)
    for (final slot in targets.keys.cast<String>().where(IconModule.needsPath))
      IconModule.targetId(slot),
];

String bindingLabel(String key) => key.startsWith('screen')
    ? '屏幕 ${key.substring(6)}'
    : IconModule.targetsByName[key.split('.').last] ?? '图标';

bool availablePath(String key, String path) {
  if (!p.isAbsolute(path) ||
      p.normalize(path) != path ||
      p.rootPrefix(path) == path ||
      (Platform.isWindows && !RegExp(r'^[A-Za-z]:\\').hasMatch(path)) ||
      isLinkedImportPath(path)) {
    return false;
  }
  return switch (key) {
    'desktop.icon.folder' => Directory(path).existsSync(),
    'desktop.icon.shortcut' =>
      p.extension(path).toLowerCase() == '.lnk' && File(path).existsSync(),
    _ => false,
  };
}

Host receivingHost(
  Host host,
  Map<String, String> bindings, {
  Iterable<String>? screens,
}) {
  final caps = {
    for (final c in host.capabilities)
      if (screens == null || !c.startsWith('monitor:')) c,
    if (screens != null)
      for (final screen in screens) 'monitor:$screen',
  };
  return Host(
    platform: host.platform,
    library: host.library,
    modules: host.modules,
    profile: host.profile,
    build: host.build,
    capabilities: caps,
    restrictModule: host.restrictModule,
    restrictTarget: host.restrictTarget,
    bindings: {
      for (final e in bindings.entries)
        if (e.key.startsWith('screen')
            ? caps.contains('monitor:${e.value}')
            : availablePath(e.key, e.value))
          e.key: e.value,
    },
  );
}

Plan bindAndPrepare(Bundle bundle, Set<String> selected, Host receiver) =>
    prepare(bundle, selected, receivingHost(receiver, receiver.bindings));
