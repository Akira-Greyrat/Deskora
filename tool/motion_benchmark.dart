// Dedicated Windows release entrypoint. Run outside the shipped application.
// flutter build windows --release --target tool/motion_benchmark.dart
// Set DESKORA_MOTION_LOG to a new absolute file path before starting the runner.
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show FrameTiming;

import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:deskora/main.dart' show DeskoraApp;

import 'package:deskora/library/store.dart';
import 'package:deskora/library/import_view.dart';

WidgetsBinding get binding => WidgetsBinding.instance;
final frames = <FrameTiming>[];
final file = File(Platform.environment['DESKORA_MOTION_LOG']!);
void logLine(String line) =>
    file.writeAsStringSync('$line\n', mode: FileMode.append);
Future<void> wait(int ms) => Future.delayed(Duration(milliseconds: ms));

Element keyed(String key) {
  Element? found;
  void visit(Element node) {
    if (node.widget.key == ValueKey(key)) found = node;
    if (found == null) node.visitChildren(visit);
  }

  visit(binding.rootElement!);
  return found ?? (throw StateError('No $key'));
}

int pointer = 100;
Future<void> tap(Offset at) async {
  final id = pointer++;
  binding.handlePointerEvent(PointerDownEvent(position: at, pointer: id));
  await wait(22);
  binding.handlePointerEvent(PointerUpEvent(position: at, pointer: id));
}

Future<void> rails() async {
  for (var i = 0; i < 8; i++) {
    final nav = keyed('nav-scroll').size!.width;
    await tap(const Offset(28, 24));
    await wait(310);
    if ((keyed('nav-scroll').size!.width - nav).abs() < 120) {
      throw StateError('Rail did not move');
    }
  }
}

Future<void> measure(String label, Future<void> Function() work) async {
  // Flutter batches release timings. Drain previous frames before starting.
  await wait(1250);
  frames.clear();
  await work();
  await wait(1250);
  final count = frames.length;
  if (count < 5) throw StateError('Too few frames $label, $count');
  String stats(int Function(FrameTiming) f) {
    final values = frames.map(f).toList()..sort();
    return [
      values[count ~/ 2],
      values[(count * .95).floor()],
      values.last,
    ].join('/');
  }

  final budget =
      1000000 / binding.platformDispatcher.views.first.display.refreshRate;
  final overBudget = frames
      .where(
        (f) =>
            f.buildDuration.inMicroseconds > budget ||
            f.rasterDuration.inMicroseconds > budget,
      )
      .length;
  final slow = frames
      .where(
        (f) =>
            f.buildDuration.inMicroseconds > 16667 ||
            f.rasterDuration.inMicroseconds > 16667,
      )
      .length;
  logLine(
    '$label n=$count overBudget=$overBudget over60=$slow buildUs=${stats((f) => f.buildDuration.inMicroseconds)} rasterUs=${stats((f) => f.rasterDuration.inMicroseconds)} totalUs=${stats((f) => f.totalSpan.inMicroseconds)}',
  );
}

Future<void> bench() async {
  final dir = await Directory.systemTemp.createTemp('deskora-motion-');
  final lib = await Library.open(dir);
  try {
    final db = sqlite3.open(p.join(dir.path, 'library.sqlite'));
    try {
      db.execute('BEGIN');
      for (var i = 0; i < 1500; i++) {
        final id = i.toRadixString(16).padLeft(64, '0');
        db.execute("INSERT INTO resources VALUES(?,'sound','wav',1024)", [id]);
        db.execute('INSERT INTO resource_names VALUES(?,?)', [
          id,
          '海风${i.toString().padLeft(5, '0')}.wav',
        ]);
      }
      db.execute('COMMIT');
    } finally {
      db.close();
    }
    runApp(DeskoraApp.desktop(library: lib));
    binding.addTimingsCallback(frames.addAll);
    await wait(1800);
    final view = binding.platformDispatcher.views.first;
    logLine(
      'size=${view.physicalSize.width}x${view.physicalSize.height} dpr=${view.devicePixelRatio} hz=${view.display.refreshRate}',
    );
    await measure('editor_rail', rails);
    final button = keyed('资源库').findRenderObject()! as RenderBox;
    await tap(button.localToGlobal(button.size.center(Offset.zero)));
    await wait(650);
    final scroll = Scrollable.of(keyed('0'.padLeft(64, '0'))).position;
    if (scroll.maxScrollExtent < 20000) throw StateError('List not populated');
    await measure('library_rail', rails);
    await measure('library_scroll', () async {
      for (final to in [8000.0, 0.0]) {
        await scroll.animateTo(
          to,
          duration: const Duration(milliseconds: 1700),
          curve: Curves.linear,
        );
        if ((scroll.pixels - to).abs() > 1) {
          throw StateError('Scroll interrupted');
        }
      }
    });
    final source = await Directory(p.join(dir.path, 'source')).create();
    final bytes = await rootBundle.load('assets/coast.jpg');
    for (var i = 0; i < 64; i++) {
      await File(p.join(source.path, '海滩$i.jpg')).writeAsBytes(
        bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
      );
    }
    final session = keyed('resource-search')
        .findAncestorWidgetOfExactType<ImportView>()!
        .session!;
    await measure('import64', () async {
      final watch = Stopwatch()..start();
      await session.start(lib, () async => [source.path]);
      watch.stop();
      final images = await lib.search(kind: 'image');
      if (session.success != 64 ||
          (images.single['names'] as List).length != 64) {
        throw StateError('Unexpected import result');
      }
      logLine('import64 durationMs=${watch.elapsedMilliseconds}');
    });
    // Import actual files while the same list is moving. Use small, distinct
    // valid PCM samples and check both the accepted count and stored assets.
    final wave = ByteData(16428)
      ..setUint32(0, 0x52494646)
      ..setUint32(4, 16420, Endian.little)
      ..setUint32(8, 0x57415645)
      ..setUint32(12, 0x666d7420)
      ..setUint32(16, 16, Endian.little)
      ..setUint16(20, 1, Endian.little)
      ..setUint16(22, 1, Endian.little)
      ..setUint32(24, 16000, Endian.little)
      ..setUint32(28, 32000, Endian.little)
      ..setUint16(32, 2, Endian.little)
      ..setUint16(34, 16, Endian.little)
      ..setUint32(36, 0x64617461)
      ..setUint32(40, 16384, Endian.little);
    final inputs = <String>[];
    for (var i = 0; i < 512; i++) {
      wave.setUint16(44, i, Endian.little);
      final input = File(p.join(source.path, '样本$i.wav'));
      await input.writeAsBytes(wave.buffer.asUint8List());
      inputs.add(input.path);
    }
    await measure('scroll_and_import512', () async {
      final watch = Stopwatch()..start();
      final job = session.start(lib, () async => inputs);
      await wait(180);
      final mover = Scrollable.of(keyed('0'.padLeft(64, '0'))).position;
      final movement = mover.animateTo(
        6500,
        duration: const Duration(milliseconds: 1400),
        curve: Curves.linear,
      );
      await job;
      watch.stop();
      await movement;
      await binding.endOfFrame;
      if ((mover.pixels - 6500).abs() > 1) {
        throw StateError('Import moved scroll position');
      }
      logLine(
        'import512 durationMs=${watch.elapsedMilliseconds} scroll=${mover.pixels}',
      );
    });
    // File checks run outside the timing window to avoid measuring the probe.
    final added = await lib.search(kind: 'sound', name: '样本');
    if (session.success != 512 ||
        added.length != 512 ||
        added.any(
          (r) =>
              lib.resolve(r['id'] as String).lengthSync() != wave.lengthInBytes,
        )) {
      throw StateError('Unexpected WAV import result');
    }
  } finally {
    runApp(const SizedBox.shrink());
    await binding.endOfFrame;
    lib.close();
    await dir.delete(recursive: true);
  }
}

Future<void> main() async {
  if (Platform.environment['DESKORA_MOTION_LOG'] == null) exit(2);
  await file.create(exclusive: true);
  WidgetsFlutterBinding.ensureInitialized();
  FlutterError.onError = (error) => logLine('ERROR $error');
  try {
    await bench();
    logLine('done');
    exit(0);
  } catch (e, s) {
    logLine('FAILED $e $s');
    exit(1);
  }
}
