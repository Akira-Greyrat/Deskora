import 'package:path/path.dart' as p;

const cursorRoles = {
  'Arrow': '普通选择',
  'Help': '帮助选择',
  'AppStarting': '后台工作',
  'Wait': '忙碌',
  'Crosshair': '精确选择',
  'IBeam': '文本选择',
  'NWPen': '手写',
  'No': '不可用',
  'SizeNS': '垂直调整',
  'SizeWE': '水平调整',
  'SizeNWSE': '对角线调整 1',
  'SizeNESW': '对角线调整 2',
  'SizeAll': '移动',
  'UpArrow': '候选选择',
  'Hand': '链接选择',
  'Pin': '位置选择',
  'Person': '人员选择',
};

final _rolesByName = {
  for (final role in cursorRoles.keys) role.toLowerCase(): role,
};
final _numberedStem = RegExp(r'^[0-9]+[_. -]+');
const _aliases = {
  'normal': 'Arrow',
  'working': 'AppStarting',
  'busy': 'Wait',
  'precision': 'Crosshair',
  'text': 'IBeam',
  'pen': 'NWPen',
  'unavailable': 'No',
  'move': 'SizeAll',
  'alternate': 'UpArrow',
  'link': 'Hand',
  'location': 'Pin',
  'selectperson': 'Person',
};

String? cursorExtension(String path) {
  final ext = p.posix.extension(path).toLowerCase();
  return ext == '.cur' || ext == '.ani' ? ext : null;
}

Map<String, String> roleMap(List<String> paths, String? inf) {
  final locations = paths.where((path) => path.toLowerCase().endsWith('.inf'));
  final directory = locations.length == 1
      ? p.posix.dirname(locations.single)
      : '.';
  return resolveCursorRoles(paths, [if (inf != null) (directory, inf)]).roles;
}

({Map<String, String> roles, Set<String> conflicts}) resolveCursorRoles(
  Iterable<String> paths,
  Iterable<(String, String)> infs,
) {
  final guesses = <String, Set<String>>{};
  final known = <String, Set<String>>{};
  for (final path in paths) {
    if (cursorExtension(path) == null) continue;
    (known[path.toLowerCase()] ??= {}).add(path);
    final stem = p.posix.basenameWithoutExtension(path).toLowerCase();
    final role =
        _rolesByName[stem] ??
        _aliases[stem] ??
        _rolesByName[stem.replaceFirst(_numberedStem, '')];
    if (role != null) (guesses[role] ??= {}).add(path);
  }

  final explicit = <String, Set<String?>>{};
  for (final (directory, inf) in infs) {
    final strings = <String, String>{};
    final records = <(String, String)>[];
    var section = '';
    for (final source in inf.split(RegExp(r'\r\n?|\n'))) {
      final line = _stripComment(source).trim();
      if (line.startsWith('[') && line.endsWith(']')) {
        section = line.substring(1, line.length - 1).trim().toLowerCase();
      } else if (line.isNotEmpty) {
        records.add((section, line));
        final equal = line.indexOf('=');
        if (section == 'strings' && equal > 0) {
          final key = line.substring(0, equal).trim().toLowerCase();
          final value = _unquote(line.substring(equal + 1));
          final previous = strings[key];
          strings[key] = previous == null || previous == value ? value : '%';
        }
      }
    }
    void map(String name, String raw) {
      final role = _rolesByName[name.toLowerCase()];
      if (role == null) return;
      final destination = _resolveInfPath(directory, _unquote(raw), strings);
      final matches = known[destination?.toLowerCase()];
      (explicit[role] ??= {}).addAll(matches ?? [null]);
    }

    for (final (section, line) in records) {
      final equal = line.indexOf('=');
      if (section == 'cursors' && equal > 0) {
        map(line.substring(0, equal).trim(), line.substring(equal + 1));
      }
      final fields = _csv(line);
      if (fields.length == 5 &&
          fields[0].toLowerCase() == 'hkcu' &&
          fields[1].toLowerCase() == r'control panel\cursors') {
        map(fields[2], fields[4]);
      }
      if (fields.length == 5 &&
          fields[0].toLowerCase() == 'hkcu' &&
          fields[1].toLowerCase() == r'control panel\cursors\schemes') {
        final values = _csv(fields[4]);
        if (values.length < 15 || values.length > 17) continue;
        final roles = cursorRoles.keys.toList();
        for (final (index, value) in values.indexed) {
          if (value.isNotEmpty) map(roles[index], value);
        }
      }
    }
  }

  final roles = <String, String>{};
  final conflicts = <String>{};
  for (final role in cursorRoles.keys) {
    final candidates = explicit[role] ?? guesses[role];
    if (candidates == null) continue;
    if (candidates.length == 1 && candidates.single != null) {
      roles[role] = candidates.single!;
    } else {
      conflicts.add(role);
    }
  }
  return (roles: roles, conflicts: conflicts);
}

String? _resolveInfPath(
  String directory,
  String value,
  Map<String, String> strings,
) {
  // Windows INF installations often prefix source names with a symbolic
  // Windows directory. Interpret it solely as a package-local reference.
  value = value.replaceFirst(
    RegExp(r'^%10%[\\/]Cursors[\\/]', caseSensitive: false),
    '',
  );
  value = value.replaceFirst(RegExp(r'^%1%[\\/]'), '');
  for (var i = 0; i < 4 && value.contains('%'); i++) {
    value = value.replaceAllMapped(
      RegExp(r'%([^%]+)%'),
      (match) => strings[match[1]!.toLowerCase()] ?? match[0]!,
    );
    if (value.length > 4096) return null;
  }
  value = value.replaceAll(r'\', '/');
  if (value.length > 4096 ||
      RegExp(r'[\x00-\x1f\x7f<>:"|?*%]').hasMatch(value) ||
      value
          .split('/')
          .any(
            (part) =>
                part.isEmpty ||
                part == '..' ||
                part.endsWith(' ') ||
                part.endsWith('.') && part != '.',
          )) {
    return null;
  }
  return p.posix.normalize(p.posix.join(directory, value));
}

String _unquote(String value) {
  final text = value.trim();
  return text.length >= 2 && text.startsWith('"') && text.endsWith('"')
      ? text.substring(1, text.length - 1)
      : text;
}

String _stripComment(String line) {
  var quoted = false;
  for (var i = 0; i < line.length; i++) {
    if (line[i] == '"') quoted = !quoted;
    if (!quoted && line[i] == ';') return line.substring(0, i);
  }
  return line;
}

List<String> _csv(String line) {
  final fields = <String>[];
  var quoted = false;
  var start = 0;
  for (var i = 0; i < line.length; i++) {
    if (line[i] == '"') quoted = !quoted;
    if (!quoted && line[i] == ',') {
      fields.add(_unquote(line.substring(start, i)));
      start = i + 1;
    }
  }
  if (quoted) return [];
  return [...fields, _unquote(line.substring(start))];
}
