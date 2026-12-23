import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'dart:io';
import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:deskora/apply/journal.dart';
import 'package:deskora/apply/module.dart';
import 'package:deskora/apply/planner.dart';
import 'package:deskora/library/store.dart';

class FakeAdapter implements PlatformAdapter {
  FakeAdapter(this.snaps);
  final Map<String, Snap> snaps;
  int writes = 0;
  void Function()? onCapture;
  @override
  Future<Snap> capture(Target target) async {
    onCapture?.call();
    return snaps[target.id]!;
  }

  @override
  Future<void> write(Target target) async => writes++;
  @override
  Future<bool> verify(Target target) async => true;
  @override
  Future<void> restore(Target target, Snap before) async {}
}

Plan _plan() => Plan(
  steps: [
    Step(Target('theme', 'dark'), {'colors'}),
  ],
);

Host _host(FakeAdapter adapter) => Host(platform: adapter);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late Library library;
  tearDown(() {
    library.close();
    root.deleteSync(recursive: true);
  });

  test('R2 备份不可写或缺失时不写系统', () async {
    root = await Directory.systemTemp.createTemp('journal-');
    library = await Library.open(root);
    final adapter = FakeAdapter({
      'theme': Snap(exists: true, files: {p.join(root.path, 'missing'): 'x'}),
    });
    final journal = Journal(library, _host(adapter));
    await expectLater(
      journal.begin(_plan()),
      throwsA(isA<FileSystemException>()),
    );
    expect(adapter.writes, 0);
  });

  test('快照区分存在、缺失和默认空值并可重读', () async {
    root = await Directory.systemTemp.createTemp('journal-');
    library = await Library.open(root);
    final source = File(p.join(root.path, 'source.bin'))
      ..writeAsStringSync('bytes');
    final adapter = FakeAdapter({
      'theme': Snap(
        exists: false,
        type: 'default',
        content: null,
        files: {source.path: 'ref'},
      ),
    });
    final journal = Journal(library, _host(adapter));
    final id = await journal.begin(_plan());
    expect(await journal.unfinished(), [id]);
    await journal.mark(id, 0, 'started');
    await journal.mark(
      id,
      0,
      'applied',
      after: Snap(exists: true, content: 'dark'),
    );
    await journal.mark(
      id,
      0,
      'verified',
      after: Snap(exists: true, type: 'string', content: 'dark'),
    );
    expect(await journal.unfinished(), isEmpty);
    expect(
      File(p.join(root.path, 'backups', id, '0.json')).existsSync(),
      isTrue,
    );
  });
  test('禁止跳过 started 和 applied', () async {
    root = await Directory.systemTemp.createTemp('journal-');
    library = await Library.open(root);
    final journal = Journal(
      library,
      _host(FakeAdapter({'theme': Snap(exists: false)})),
    );
    final id = await journal.begin(_plan());
    await expectLater(journal.mark(id, 0, 'verified'), throwsStateError);
  });
  group('日志', () {
    late FakeAdapter adapter;
    late Journal journal;
    late File theme;
    Database db() => sqlite3.open(p.join(root.path, 'library.sqlite'));
    setUp(() async {
      root = await Directory.systemTemp.createTemp('journal-');
      library = await Library.open(root);
      theme = File(p.join(root.path, 'Custom.theme'))
        ..writeAsStringSync('custom');
      adapter = FakeAdapter({
        'theme': Snap(
          exists: true,
          type: 'string',
          content: '',
          files: {theme.path: 'ref'},
        ),
        'missing': Snap(exists: false),
        'default': Snap(exists: true, type: 'default'),
      });
      journal = Journal(library, _host(adapter));
    });
    Future<void> reopen() async {
      library.close();
      library = await Library.open(root);
      journal = Journal(library, _host(adapter));
    }

    Future<String> ingest() => library.ingest(
      File(p.join(root.path, 'test.png'))..writeAsBytesSync(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNg+M/wHwAEAQH/cetH5QAAAABJRU5ErkJggg==',
        ),
      ),
    );
    test('备份目标目录无法创建，禁止进入写入', () async {
      adapter.onCapture = () {
        final transaction = library.backups
            .listSync()
            .whereType<Directory>()
            .single;
        File(p.join(transaction.path, 'files')).createSync();
      };
      await expectLater(
        journal.begin(_plan()),
        throwsA(isA<FileSystemException>()),
      );
      expect(await journal.unfinished(), isEmpty);
      expect(adapter.writes, 0);
    });
    test('写入前再次检查其他步骤的快照、文件、资源与清单，仍允许回滚', () async {
      final asset = await ingest();
      final id = await journal.begin(
        Plan(
          steps: [
            Step(Target('missing', 0), {'icons'}),
            Step(Target('theme', 'dark', assets: {asset}), {'colors'}),
          ],
        ),
      );
      final other = (await journal.load(id)).steps.last;
      for (final path in [
        p.join(library.backups.path, id, '1.json'),
        other.before.files.values.single,
        other.activeAssets.values.single,
        p.join(library.active.path, 'journal-$id.json'),
      ]) {
        final file = File(path);
        final original = file.readAsBytesSync();
        file.writeAsStringSync('corrupt');
        await expectLater(
          journal.mark(id, 0, 'started'),
          throwsA(isA<FileSystemException>()),
        );
        expect(library.journalRead(id).state, 'prepared');
        file.writeAsBytesSync(original);
      }
      await journal.mark(id, 0, 'started');
      File(other.before.files.values.single).deleteSync();
      await expectLater(
        journal.mark(id, 1, 'started'),
        throwsA(isA<FileSystemException>()),
      );
      await journal.mark(id, 0, 'restored');
      expect(library.journalRead(id).steps.first['state'], 'restored');
      expect(adapter.writes, 0);
    });

    test('旧日志补回文件引用，重复打开不重复插入', () async {
      final id = await journal.begin(_plan());
      final database = db();
      try {
        database.execute(
          'DELETE FROM journal_dependencies; DELETE FROM journal_targets;',
        );
        await reopen();
        await reopen();
        expect(
          database.select(
            "SELECT reference FROM journal_dependencies WHERE transaction_id=? AND kind='file'",
            [id],
          ).single['reference'],
          theme.path,
        );
      } finally {
        database.close();
      }
    });
    test('重启保留多步快照、预期、实际和历史引用', () async {
      final asset = await ingest();
      final second = File(p.join(root.path, 'second'))
        ..writeAsStringSync('other');
      final id = await journal.begin(
        Plan(
          steps: [
            Step(Target('theme', 'dark', assets: {asset}), {'colors'}),
            Step(Target('missing', 0, fileRefs: {second.path}), {'icons'}),
            Step(Target('default', false), {'ime'}),
          ],
        ),
      );
      await journal.mark(id, 0, 'started');
      await reopen();
      final record = await journal.load(id);
      expect(record.steps.first.state, 'started');
      expect(record.plan.steps.first.target.desired, 'dark');
      expect(record.steps.map((s) => s.before.exists), [true, false, true]);
      expect(record.steps.first.before.content, '');
      expect(record.steps.last.before.type, 'default');
      expect(record.steps.first.metadata[theme.path]!['size'], 6);
      expect(record.steps.first.metadata[theme.path]!['attributes'], isNotNull);
      expect(
        File(record.steps.first.before.files.values.single).readAsStringSync(),
        'custom',
      );
      expect(
        File(record.steps[1].before.files.values.single).readAsStringSync(),
        'other',
      );
      final active = File(record.steps.first.activeAssets[asset]!);
      expect(
        active.readAsBytesSync(),
        library.resolve(asset).readAsBytesSync(),
      );
      await expectLater(journal.mark(id, 0, 'applied'), throwsStateError);
      await expectLater(
        journal.mark('invalid', 0, 'started'),
        throwsStateError,
      );
      await expectLater(journal.mark(id, 3, 'started'), throwsStateError);
      await expectLater(journal.mark(id, 0, 'alien'), throwsStateError);
      for (var i = 0; i < 3; i++) {
        expect(await journal.unfinished(), [id]);
        if (i > 0) await journal.mark(id, i, 'started');
        await journal.mark(
          id,
          i,
          'applied',
          after: Snap(exists: true, content: i),
        );
        await journal.mark(id, i, 'verified');
      }
      await reopen();
      expect(await journal.unfinished(), isEmpty);
      expect((await journal.load(id)).steps.first.after!.content, 0);
      expect(await library.remove(asset), isFalse);
      final database = db();
      try {
        expect(
          database
              .select(
                'SELECT target FROM journal_steps WHERE step=0 ORDER BY sequence',
              )
              .map((r) => r['target']),
          List.filled(4, 'theme'),
        );
        expect(
          database.select(
            "SELECT * FROM journal_dependencies WHERE kind='file'",
          ),
          hasLength(2),
        );
      } finally {
        database.close();
      }
      active.writeAsStringSync('corrupt');
      await expectLater(journal.load(id), throwsA(isA<FileSystemException>()));
    });
    test('拒绝已篡改的资源', () async {
      final asset = await ingest();
      library.resolve(asset).writeAsStringSync('bad');
      await expectLater(
        journal.begin(
          Plan(
            steps: [
              Step(Target('theme', 'dark', assets: {asset}), {'colors'}),
            ],
          ),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(adapter.writes, 0);
    });
    test('独占锁阻止读取', () async {
      final unlock = _denyRead(theme);
      try {
        await expectLater(
          journal.begin(_plan()),
          throwsA(isA<FileSystemException>()),
        );
        expect(adapter.writes, 0);
      } finally {
        unlock();
      }
    }, skip: !Platform.isWindows);
    test('延迟外键在 SQLite 提交时失败，整批回滚', () async {
      final database = db();
      try {
        database.execute("""
          CREATE TABLE injected (ref TEXT REFERENCES resources(id) DEFERRABLE INITIALLY DEFERRED);
          CREATE TRIGGER force_failure AFTER UPDATE ON journal_transactions WHEN new.state='prepared'
          BEGIN INSERT INTO injected VALUES('missing'); END;
        """);
        await expectLater(
          journal.begin(_plan()),
          throwsA(isA<SqliteException>()),
        );
        expect(database.select('SELECT * FROM journal_steps'), isEmpty);
        expect(database.select('SELECT * FROM journal_dependencies'), isEmpty);
        expect(
          database
              .select('SELECT state FROM journal_transactions')
              .single['state'],
          'failed',
        );
        expect(adapter.writes, 0);
      } finally {
        database.close();
      }
    });
    test('崩溃中断捕获与已开始事务分别处理', () async {
      final id = await journal.begin(_plan());
      final database = db();
      try {
        database.execute(
          "INSERT INTO journal_transactions SELECT 'crash','capturing',plan,created FROM journal_transactions",
        );
      } finally {
        database.close();
      }
      await reopen();
      expect(await journal.unfinished(), [id]);
      expect(library.journalRead('crash').state, 'failed');
      File(p.join(root.path, 'backups', id, '0.json')).writeAsStringSync('{}');
      await expectLater(journal.load(id), throwsA(isA<FileSystemException>()));
    });
  });
}

void Function() _denyRead(File file) {
  final kernel = DynamicLibrary.open('kernel32.dll');
  final open = kernel
      .lookupFunction<
        IntPtr Function(
          Pointer<Utf16>,
          Uint32,
          Uint32,
          Pointer<Void>,
          Uint32,
          Uint32,
          IntPtr,
        ),
        int Function(Pointer<Utf16>, int, int, Pointer<Void>, int, int, int)
      >('CreateFileW');
  final close = kernel
      .lookupFunction<Int32 Function(IntPtr), int Function(int)>('CloseHandle');
  final path = file.path.toNativeUtf16();
  final handle = open(path, 0x80000000, 0, nullptr, 3, 0x80, 0);
  malloc.free(path);
  expect(handle, isNot(-1));
  return () => close(handle);
}
