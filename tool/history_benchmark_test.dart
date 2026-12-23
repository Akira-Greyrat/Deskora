import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:deskora/library/store.dart';

// Synthetic index only. Does not call a desktop adapter or load real backups.
void main() {
  test('比较 2000 条启动日志的新旧查询结果与耗时', () async {
    final dir = await Directory.systemTemp.createTemp('deskora-history-');
    final library = await Library.open(dir);
    addTearDown(() async {
      library.close();
      await dir.delete(recursive: true);
    });
    final db = sqlite3.open(p.join(dir.path, 'library.sqlite'));
    try {
      db.execute('BEGIN');
      for (var i = 0; i < 2000; i++) {
        final id = 'tx-$i';
        final state = i % 80 == 0
            ? 'conflict'
            : i % 91 == 0
            ? 'failed'
            : i % 41 == 0
            ? 'in_progress'
            : i.isEven
            ? 'verified'
            : 'restored';
        db.execute("INSERT INTO journal_transactions VALUES(?,?,'{}',?)", [
          id,
          state,
          i,
        ]);
        if (i % 19 == 0) continue;
        db.execute("INSERT INTO journal_targets VALUES(?,0,'{}')", [id]);
        for (final stage in ['started', state]) {
          db.execute(
            "INSERT INTO journal_steps(transaction_id,step,target,before_snap,state) VALUES(?,0,'screen','{}',?)",
            [id, stage],
          );
        }
      }
      db.execute('COMMIT');
    } finally {
      db.close();
    }
    List<String> scan() => [
      for (final id in library.journalHistory())
        if ((() {
          final r = library.journalRead(id);
          return r.steps.isNotEmpty &&
              !{'verified', 'restored'}.contains(r.state);
        })())
          id,
    ];
    final expected = scan();
    expect(expected, isNotEmpty);
    expect(library.pendingJournalIds(), expected);
    final before = <int>[], after = <int>[];
    for (var i = 0; i < 7; i++) {
      final watch = Stopwatch()..start();
      final a = scan();
      before.add(watch.elapsedMicroseconds);
      watch.reset();
      final b = library.pendingJournalIds();
      after.add(watch.elapsedMicroseconds);
      expect(b, a);
    }
    before.sort();
    after.sort();
    // ignore: avoid_print
    print(
      'HISTORY matches=${expected.length} oldMedianUs=${before[3]} newMedianUs=${after[3]} before=$before after=$after',
    );
  });
}
