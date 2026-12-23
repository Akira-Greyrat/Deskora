import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';

import '../windows/import_path.dart';
import 'png.dart';

export '../windows/import_path.dart' show isLinkedImportPath;

enum ImportStatus { success, missing, unsupported, corrupt }

class LibraryImportException implements Exception {
  const LibraryImportException(this.status);

  final ImportStatus status;
}

const maxResourceBytes = 32 * 1024 * 1024;

const resourceKinds = {
  'jpg': 'image',
  'jpeg': 'image',
  'png': 'image',
  'cur': 'cursor',
  'ani': 'cursor',
  'ico': 'icon',
  'wav': 'sound',
};

class Library {
  Library._(this.assets, this.active, this.staging, this.backups, this._db);

  final Directory assets, active, staging, backups;
  final Database _db;
  // Reuse successful image decodes only within this open library. Both the
  // staged copy and any existing destination still get their own byte checks.
  final _decodedImages = <String>{};

  static final _pending = <String, Future<void>>{};
  static final _assetName = RegExp(r'^([a-f0-9]{64})\.[a-z]+$');
  static final _stagedName = RegExp(r'^(?:[a-f0-9]{64}\.)?ingest-.*\.part$');

  static Future<T> _locked<T>(
    Directory staging,
    Future<T> Function() action,
  ) async {
    final key = Platform.isWindows ? staging.path.toLowerCase() : staging.path;
    final previous = _pending[key];
    final done = Completer<void>();
    _pending[key] = done.future;
    try {
      await previous;
      final lock = File(p.join(staging.path, '.lock'));
      if (isLinkedImportPath(lock.path)) {
        throw FileSystemException('资源库锁文件不可用', lock.path);
      }
      final handle = await lock.open(mode: FileMode.append);
      try {
        await handle.lock(FileLock.blockingExclusive);
        return await action();
      } finally {
        await handle.close();
      }
    } finally {
      done.complete();
      if (identical(_pending[key], done.future)) _pending.remove(key);
    }
  }

  static Future<Library> open(Directory root) async {
    final base = p.normalize(p.absolute(root.path));
    final directories = <Directory>[];
    for (final name in ['assets', 'active', 'staging', 'backups']) {
      final directory = Directory(p.join(base, name));
      if (isLinkedImportPath(directory.path)) {
        throw FileSystemException('资源库目录不可为链接', directory.path);
      }
      await directory.create(recursive: true);
      directories.add(directory);
    }
    final [assets, active, staging, backups] = directories;
    return _locked(staging, () async {
      final index = p.join(base, 'library.sqlite');
      if (isLinkedImportPath(index)) {
        throw FileSystemException('资源索引不可为链接', index);
      }
      final db = sqlite3.open(index);
      try {
        db.execute('PRAGMA foreign_keys = ON');
        db.execute('PRAGMA busy_timeout = 5000');
        db.execute("""
          CREATE TABLE IF NOT EXISTS resources (
            id TEXT PRIMARY KEY, kind TEXT NOT NULL, extension TEXT NOT NULL,
            size INTEGER NOT NULL
          );
          CREATE TABLE IF NOT EXISTS resource_names (
            resource_id TEXT NOT NULL REFERENCES resources(id) ON DELETE CASCADE,
            name TEXT NOT NULL,
            PRIMARY KEY (resource_id, name)
          );
          CREATE TABLE IF NOT EXISTS versions (
            id INTEGER PRIMARY KEY AUTOINCREMENT, kind TEXT NOT NULL,
            name TEXT NOT NULL, data TEXT NOT NULL, scope TEXT NOT NULL
          );
          CREATE TABLE IF NOT EXISTS local_bindings (
            version_id INTEGER PRIMARY KEY REFERENCES versions(id) ON DELETE CASCADE,
            data TEXT NOT NULL
          );
          CREATE TABLE IF NOT EXISTS refs (
            version_id INTEGER NOT NULL REFERENCES versions(id),
            resource_id TEXT NOT NULL REFERENCES resources(id),
            PRIMARY KEY (version_id, resource_id)
          );
          CREATE INDEX IF NOT EXISTS refs_by_resource ON refs(resource_id);
          CREATE TABLE IF NOT EXISTS hidden_wallpapers (
            resource_id TEXT PRIMARY KEY REFERENCES resources(id) ON DELETE CASCADE
          );
          CREATE TABLE IF NOT EXISTS hidden_cursor_schemes (
            version_id INTEGER PRIMARY KEY REFERENCES versions(id) ON DELETE CASCADE
          );
          CREATE TABLE IF NOT EXISTS favorites (
            resource_id TEXT PRIMARY KEY REFERENCES resources(id) ON DELETE CASCADE
          );
          CREATE TABLE IF NOT EXISTS journal_transactions (
            id TEXT PRIMARY KEY, state TEXT NOT NULL, plan TEXT NOT NULL,
            created INTEGER NOT NULL
          );
          CREATE TABLE IF NOT EXISTS journal_releases (
            id TEXT REFERENCES journal_transactions(id) ON DELETE CASCADE,
            step INTEGER, module TEXT, PRIMARY KEY(id,step,module)
          );
          CREATE TABLE IF NOT EXISTS journal_steps (
            sequence INTEGER PRIMARY KEY AUTOINCREMENT,
            transaction_id TEXT NOT NULL REFERENCES journal_transactions(id)
              ON DELETE CASCADE,
            step INTEGER NOT NULL, target TEXT NOT NULL, before_snap TEXT NOT NULL,
            after_snap TEXT, state TEXT NOT NULL
          );
          CREATE TABLE IF NOT EXISTS journal_dependencies (
            transaction_id TEXT NOT NULL REFERENCES journal_transactions(id)
              ON DELETE CASCADE,
            step INTEGER NOT NULL, kind TEXT NOT NULL, reference TEXT NOT NULL
          );
        """);
        // Legacy package attachments have only a digest filename.
        if (db
            .select(
              "SELECT 1 FROM sqlite_master WHERE type='table' AND name='imported_icons'",
            )
            .isEmpty) {
          db.execute("""
          BEGIN;
          CREATE TABLE imported_icons (
            resource_id TEXT PRIMARY KEY REFERENCES resources(id) ON DELETE CASCADE,
            name TEXT NOT NULL
          );
          INSERT INTO imported_icons(resource_id,name)
          SELECT r.id, MIN(n.name) FROM resources r
          JOIN resource_names n ON n.resource_id = r.id
          WHERE r.kind = 'icon' AND lower(n.name) != (r.id || '.ico')
          GROUP BY r.id;
          COMMIT;
        """);
        }
        final library = Library._(assets, active, staging, backups, db);
        library._upgradeJournal();
        await library._recover();
        return library;
      } catch (_) {
        db.close();
        rethrow;
      }
    });
  }

  static final _removedName = RegExp(
    r'^([a-f0-9]{64}\.[a-z]+)\.removed(?:\.([0-9]+))?$',
  );

  static Future<void> _discard(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // A sharing violation can outlive this operation. Retry on next open.
    }
  }

  Future<void> _recover() async {
    final referenced = _db
        .select('SELECT DISTINCT resource_id FROM refs')
        .map((row) => row['resource_id'])
        .toSet();
    final indexed = _db
        .select('SELECT id, extension FROM resources')
        .map((row) => '${row['id']}.${row['extension']}')
        .toSet();
    final failedRestores = <String, FileSystemException>{};
    await for (final entity in staging.list(followLinks: false)) {
      if (entity is! File || isLinkedImportPath(entity.path)) continue;
      final name = p.basename(entity.path);
      final removedAsset = _removedName.firstMatch(name)?.group(1);
      if (removedAsset != null) {
        final destination = File(p.join(assets.path, removedAsset));
        if (indexed.contains(removedAsset) && !await destination.exists()) {
          // A crash between parking the asset and committing the removal.
          if (isLinkedImportPath(destination.path)) {
            throw FileSystemException('资源文件不可为链接', destination.path);
          }
          try {
            await entity.rename(destination.path);
            failedRestores.remove(removedAsset);
          } on FileSystemException catch (error) {
            // Another parked copy of the same content may still be movable.
            failedRestores[removedAsset] = error;
          }
        } else {
          await _discard(entity);
        }
      } else if (_stagedName.hasMatch(name) &&
          !referenced.contains(name.split('.').first)) {
        await _discard(entity);
      }
    }
    if (failedRestores.isNotEmpty) throw failedRestores.values.first;
    // A crash between rename and SQLite commit can leave an unindexed asset.
    await for (final entity in assets.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (entity is File &&
          _assetName.hasMatch(name) &&
          !indexed.contains(name) &&
          !isLinkedImportPath(entity.path)) {
        await _discard(entity);
      }
    }
  }

  T _transaction<T>(T Function() action) {
    _db.execute('BEGIN IMMEDIATE');
    try {
      final result = action();
      _db.execute('COMMIT');
      return result;
    } catch (_) {
      _db.execute('ROLLBACK');
      rethrow;
    }
  }

  File _asset(String id, String extension) =>
      File(p.join(assets.path, '$id.$extension'));

  Future<String> ingest(
    File source, {
    FutureOr<void> Function()? beforeCommit,
  }) async => (await _ingestAll(
    {source: null},
    direct: true,
    beforeCommit: beforeCommit,
  )).single;

  Future<List<Map<String, Object?>>> importedIcons() async {
    final rows = _db.select("""
      SELECT r.id, r.size, i.name FROM imported_icons i
      JOIN resources r ON r.id = i.resource_id
      ORDER BY i.name COLLATE NOCASE, r.id
    """);
    return [
      for (final row in rows) {...row},
    ];
  }

  /// Commits an entire set of resources together. Expected content IDs bind
  /// each validated package entry to the bytes staged for publication.
  Future<List<String>> ingestAll(Map<File, String> sources) =>
      _ingestAll(sources);

  /// Resource rows, version and refs must either all commit or all roll back.
  Future<int> ingestVersion(
    Map<File, String> sources,
    String kind,
    String name,
    Map<String, Object?> data,
    Set<String> refs,
  ) async {
    final encoded = jsonEncode(data);
    late int version;
    await _ingestAll(
      sources,
      insertVersion: () {
        version = _insertVersion('active', kind, name, encoded, refs);
      },
    );
    return version;
  }

  Future<List<String>> _ingestAll(
    Map<File, String?> sources, {
    FutureOr<void> Function()? beforeCommit,
    bool direct = false,
    void Function()? insertVersion,
  }) => _locked(staging, () async {
    final prepared = <_PreparedResource>[];
    final published = <File>[];
    var committed = false;
    try {
      for (final source in sources.entries) {
        final resource = await _prepare(source.key);
        prepared.add(resource);
        if (source.value != null && resource.id != source.value) {
          throw _corrupt;
        }
      }
      final storedExtensions = <String, String>{};
      for (final resource in prepared) {
        final existing = _db.select(
          'SELECT extension FROM resources WHERE id = ?',
          [resource.id],
        );
        final extension = storedExtensions.putIfAbsent(
          resource.id,
          () => existing.isEmpty
              ? (resource.extension == 'jpeg' ? 'jpg' : resource.extension)
              : existing.single['extension'] as String,
        );
        final destination = _asset(resource.id, extension);
        if (isLinkedImportPath(destination.path)) {
          throw FileSystemException('资源文件不可为链接', destination.path);
        }
        if (!await destination.exists()) {
          final file = await resource.temporary.rename(destination.path);
          if (existing.isEmpty) published.add(file);
        } else if (await destination.length() != resource.size ||
            (await sha256.bind(destination.openRead()).single).toString() !=
                resource.id) {
          throw _corrupt;
        }
      }
      await beforeCommit?.call();
      _transaction(() {
        for (final resource in prepared) {
          _db.execute('INSERT OR IGNORE INTO resources VALUES (?, ?, ?, ?)', [
            resource.id,
            resource.kind,
            storedExtensions[resource.id],
            resource.size,
          ]);
          _db.execute('INSERT OR IGNORE INTO resource_names VALUES (?, ?)', [
            resource.id,
            resource.name,
          ]);
          if (direct && resource.kind == 'icon') {
            _db.execute('INSERT OR REPLACE INTO imported_icons VALUES (?, ?)', [
              resource.id,
              resource.name,
            ]);
          }
        }
        insertVersion?.call();
      });
      committed = true;
      return [for (final resource in prepared) resource.id];
    } finally {
      if (!committed) {
        for (final file in published) {
          await _discard(file);
        }
      }
      for (final resource in prepared) {
        await _discard(resource.temporary);
      }
    }
  });

  Future<_PreparedResource> _prepare(File source) async {
    final original = File(p.normalize(p.absolute(source.path)));
    if (isLinkedImportPath(original.path)) {
      throw const LibraryImportException(ImportStatus.unsupported);
    }
    if (!await original.exists()) {
      throw const LibraryImportException(ImportStatus.missing);
    }
    final name = p.basename(original.path);
    final extension = p.extension(name).replaceFirst('.', '').toLowerCase();
    final kind = resourceKinds[extension];
    if (kind == null || name.contains(':')) {
      throw const LibraryImportException(ImportStatus.unsupported);
    }
    final size = await original.length();
    if (size == 0 || size > maxResourceBytes) {
      throw const LibraryImportException(ImportStatus.corrupt);
    }
    await _validate(original, extension, size, decode: false);
    var nonce = DateTime.now().microsecondsSinceEpoch;
    File temporary;
    do {
      temporary = File(p.join(staging.path, 'ingest-$nonce.part'));
      nonce++;
    } while (FileSystemEntity.typeSync(temporary.path, followLinks: false) !=
        FileSystemEntityType.notFound);
    await temporary.create(exclusive: true);
    try {
      final output = temporary.openWrite();
      Digest? copied;
      final hash = sha256.startChunkedConversion(
        _DigestSink((value) => copied = value),
      );
      var bytes = 0;
      try {
        await output.addStream(
          original.openRead().map((chunk) {
            bytes += chunk.length;
            if (bytes > size) {
              throw const LibraryImportException(ImportStatus.corrupt);
            }
            hash.add(chunk);
            return chunk;
          }),
        );
        await output.flush();
      } finally {
        hash.close();
        await output.close();
      }
      final staged = await temporary.open(mode: FileMode.append);
      try {
        await staged.flush();
      } finally {
        await staged.close();
      }
      final check = await sha256.bind(temporary.openRead()).single;
      if (bytes != size || check != copied) {
        throw const LibraryImportException(ImportStatus.corrupt);
      }
      final id = check.toString();
      final cacheKey = '$id.$extension';
      if (kind != 'image' || !_decodedImages.contains(cacheKey)) {
        await _validate(temporary, extension, size, decode: true);
        if (kind == 'image') {
          if (_decodedImages.length >= 512) {
            _decodedImages.remove(_decodedImages.first);
          }
          _decodedImages.add(cacheKey);
        }
      }
      return _PreparedResource(temporary, id, name, extension, kind, size);
    } catch (_) {
      await _discard(temporary);
      rethrow;
    }
  }

  File resolve(String id) {
    final rows = _db.select('SELECT extension FROM resources WHERE id = ?', [
      id,
    ]);
    if (rows.isEmpty) throw ArgumentError.value(id, 'id', '找不到资源');
    final file = _asset(id, rows.single['extension'] as String);
    if (isLinkedImportPath(file.path) || !file.existsSync()) {
      throw FileSystemException('找不到资源文件', file.path);
    }
    return file;
  }

  Future<int> save(
    String kind,
    String name,
    Map<String, Object?> data,
    Set<String> refs,
  ) => _save('active', kind, name, data, refs);

  Future<int> saveBackup(
    String kind,
    String name,
    Map<String, Object?> data,
    Set<String> refs,
  ) => _save('backup', kind, name, data, refs);

  Future<int> _save(
    String scope,
    String kind,
    String name,
    Map<String, Object?> data,
    Set<String> refs,
  ) async {
    final encoded = jsonEncode(data);
    return _transaction(() => _insertVersion(scope, kind, name, encoded, refs));
  }

  int _insertVersion(
    String scope,
    String kind,
    String name,
    String encoded,
    Set<String> refs,
  ) {
    for (final id in refs) {
      resolve(id);
    }
    _db.execute(
      'INSERT INTO versions(kind, name, data, scope) VALUES (?, ?, ?, ?)',
      [kind, name, encoded, scope],
    );
    final version = _db.lastInsertRowId;
    for (final ref in refs) {
      _db.execute('INSERT INTO refs VALUES (?, ?)', [version, ref]);
    }
    return version;
  }

  Future<List<Map<String, Object?>>> versions(String kind) async => [
    for (final row in _db.select(
      "SELECT id, name FROM versions WHERE scope = 'active' AND kind = ? ORDER BY id DESC",
      [kind],
    ))
      {'id': row['id'], 'name': row['name']},
  ];

  Future<Map<String, Object?>> loadVersion(int version) async {
    final rows = _db.select('SELECT data FROM versions WHERE id = ?', [
      version,
    ]);
    if (rows.isEmpty) throw ArgumentError.value(version, 'version', '找不到版本');
    return (jsonDecode(rows.single['data'] as String) as Map<String, dynamic>)
        .cast<String, Object?>();
  }

  Map<String, String> readBindings(int version) {
    final rows = _db.select(
      'SELECT data FROM local_bindings WHERE version_id = ?',
      [version],
    );
    if (rows.isEmpty) return {};
    return Map<String, String>.from(
      jsonDecode(rows.single['data'] as String) as Map,
    );
  }

  void writeBindings(int version, Map<String, String> bindings) {
    _db.execute('INSERT OR REPLACE INTO local_bindings VALUES (?, ?)', [
      version,
      jsonEncode(bindings),
    ]);
  }

  // Only the newest schemes are needed to label content-addressed imports.
  // Keep version data out of the ordinary resource search hot path.
  Iterable<Map<String, Object?>> recentSchemeContents() sync* {
    for (final row in _db.select(
      "SELECT data FROM versions WHERE scope = 'active' AND kind = 'scheme' ORDER BY id DESC LIMIT 32",
    )) {
      try {
        final value = jsonDecode(row['data'] as String);
        if (value is Map<String, Object?>) yield value;
      } on FormatException {
        continue;
      }
    }
  }

  Future<List<Map<String, Object?>>> search({
    String? kind,
    String? name,
    bool favoritesOnly = false,
  }) async {
    final rows = _db.select(
      """
      SELECT r.id, r.kind, r.size, n.name, f.resource_id IS NOT NULL AS favorite
      FROM resources r JOIN resource_names n ON n.resource_id = r.id
      LEFT JOIN favorites f ON f.resource_id = r.id
      WHERE (? IS NULL OR r.kind = ?) AND (? = 0 OR f.resource_id IS NOT NULL)
      ORDER BY n.name COLLATE NOCASE, r.id
    """,
      [kind, kind, favoritesOnly ? 1 : 0],
    );
    final query = name?.trim().toLowerCase() ?? '';
    final records = <String, Map<String, Object?>>{};
    final matchingNames = <String, String>{};
    for (final row in rows) {
      final id = row['id'] as String;
      final alias = row['name'] as String;
      final entry = records.putIfAbsent(
        id,
        () => {
          'id': id,
          'kind': row['kind'],
          'size': row['size'],
          'favorite': row['favorite'] == 1,
          'names': <String>[],
        },
      );
      (entry['names'] as List<String>).add(alias);
      if (alias.toLowerCase().contains(query)) {
        matchingNames.putIfAbsent(id, () => alias);
      }
    }
    return [
      for (final entry in matchingNames.entries)
        {...records[entry.key]!, 'name': entry.value},
    ];
  }

  Future<void> favorite(String id, bool enabled) async {
    if (enabled) {
      _db.execute('INSERT OR IGNORE INTO favorites VALUES (?)', [id]);
    } else {
      _db.execute('DELETE FROM favorites WHERE resource_id = ?', [id]);
    }
  }

  Set<String> get hiddenWallpapers => {
    for (final row in _db.select('SELECT resource_id FROM hidden_wallpapers'))
      row['resource_id'] as String,
  };

  void showWallpaper(String id) {
    _db.execute('DELETE FROM hidden_wallpapers WHERE resource_id = ?', [id]);
  }

  Set<int> get hiddenCursorSchemes => {
    for (final row in _db.select(
      'SELECT version_id FROM hidden_cursor_schemes',
    ))
      row['version_id'] as int,
  };

  // Keep a shared image available to its owners, but out of the picker.
  Future<bool> removeWallpaper(String id) => _withRemoval((removeUnused) {
    if (_db.select("SELECT 1 FROM resources WHERE id=? AND kind='image'", [
      id,
    ]).isEmpty) {
      throw ArgumentError.value(id);
    }
    if (removeUnused(id)) return true;
    _db.execute('INSERT OR IGNORE INTO hidden_wallpapers VALUES (?)', [id]);
    return false;
  });

  Future<void> removeCursorSuite(int version, Iterable<int> schemeCopies) =>
      _withRemoval((removeUnused) {
        final kind = _db.select(
          "SELECT kind FROM versions WHERE id=? AND scope='active'",
          [version],
        ).single['kind'];
        if (kind != 'cursor' && kind != 'scheme') {
          throw ArgumentError.value(version);
        }
        // Otherwise the same set reappears via the legacy scheme fallback.
        for (final id in {...schemeCopies, if (kind == 'scheme') version}) {
          _db.execute(
            """
            INSERT OR IGNORE INTO hidden_cursor_schemes
            SELECT id FROM versions WHERE id=? AND kind='scheme' AND scope='active'
          """,
            [id],
          );
        }
        if (kind == 'scheme') return;
        final candidates = _db.select(
          """
          SELECT r.id FROM refs f JOIN resources r ON r.id = f.resource_id
          WHERE f.version_id=? AND (r.kind='cursor' OR
            r.id IN (SELECT resource_id FROM hidden_wallpapers))
        """,
          [version],
        );
        _db.execute('DELETE FROM refs WHERE version_id=?', [version]);
        _db.execute('DELETE FROM versions WHERE id=?', [version]);
        for (final row in candidates) {
          removeUnused(row['id'] as String);
        }
      });

  Future<bool> remove(String id) =>
      _withRemoval((removeUnused) => removeUnused(id));

  bool _removeUnused(String id, Map<File, String> parked) {
    if (_db.select(
          "SELECT 1 FROM journal_dependencies WHERE kind='asset' AND reference=? LIMIT 1",
          [id],
        ).isNotEmpty ||
        _db.select('SELECT 1 FROM refs WHERE resource_id = ? LIMIT 1', [
          id,
        ]).isNotEmpty) {
      return false;
    }
    final rows = _db.select('SELECT extension FROM resources WHERE id = ?', [
      id,
    ]);
    if (rows.isEmpty) return false;
    final file = _asset(id, rows.single['extension'] as String);
    if (isLinkedImportPath(file.path)) {
      throw FileSystemException('资源文件不可为链接', file.path);
    }
    if (file.existsSync()) {
      final name = p.basename(file.path);
      var sequence = DateTime.now().microsecondsSinceEpoch;
      String parkedPath;
      do {
        parkedPath = p.join(staging.path, '$name.removed.$sequence');
        sequence++;
      } while (FileSystemEntity.typeSync(parkedPath, followLinks: false) !=
              FileSystemEntityType.notFound ||
          isLinkedImportPath(parkedPath));
      parked[file.renameSync(parkedPath)] = file.path;
    }
    _db.execute('DELETE FROM resources WHERE id = ?', [id]);
    return true;
  }

  // Park files alongside the database transaction so a failed multi-file
  // removal can restore every asset, including after a process interruption.
  Future<T> _withRemoval<T>(
    T Function(bool Function(String) removeUnused) action,
  ) => _locked(staging, () async {
    final parked = <File, String>{};
    late final T result;
    try {
      result = _transaction(() => action((id) => _removeUnused(id, parked)));
    } catch (_) {
      for (final entry in parked.entries) {
        entry.key.renameSync(entry.value);
      }
      rethrow;
    }
    for (final file in parked.keys) {
      await _discard(file);
    }
    return result;
  });

  void _upgradeJournal() => _transaction(() {
    if (!_db
        .select("PRAGMA table_info(journal_steps)")
        .any((row) => row['name'] == 'sequence')) {
      _db.execute("""
        ALTER TABLE journal_steps RENAME TO old_steps;
        CREATE TABLE journal_steps (
          sequence INTEGER PRIMARY KEY AUTOINCREMENT,
          transaction_id TEXT NOT NULL REFERENCES journal_transactions(id) ON DELETE CASCADE,
          step INTEGER NOT NULL, target TEXT NOT NULL, before_snap TEXT NOT NULL,
          after_snap TEXT, state TEXT NOT NULL
        );
        INSERT INTO journal_steps(transaction_id, step, target, before_snap, after_snap, state)
        SELECT transaction_id, step, target, before_snap, after_snap, state FROM old_steps;
        DROP TABLE old_steps;
      """);
    }
    _db.execute("""
      CREATE INDEX IF NOT EXISTS journal_history ON journal_steps(transaction_id,step,sequence);
      CREATE INDEX IF NOT EXISTS journal_refs ON journal_dependencies(kind,reference);
      CREATE TABLE IF NOT EXISTS journal_targets (
        transaction_id TEXT NOT NULL REFERENCES journal_transactions(id) ON DELETE CASCADE,
        step INTEGER NOT NULL, expected TEXT NOT NULL,
        PRIMARY KEY(transaction_id,step)
      );
      UPDATE journal_transactions SET state='failed' WHERE state='capturing';
    """);
    // Old builds overwrote the target id on mark. Recover it from the plan.
    for (final row in _db.select(
      'SELECT id,plan FROM journal_transactions WHERE EXISTS (SELECT 1 FROM journal_steps WHERE transaction_id=id) AND NOT EXISTS (SELECT 1 FROM journal_targets WHERE transaction_id=id)',
    )) {
      final steps = jsonDecode(row['plan'])['steps'] as List;
      for (final (index, step) in steps.indexed) {
        final target = step['target'];
        _db.execute('INSERT INTO journal_targets VALUES (?,?,?)', [
          row['id'],
          index,
          jsonEncode(target),
        ]);
        _db.execute(
          "UPDATE journal_steps SET target=? WHERE transaction_id=? AND step=? AND target=''",
          [target['id'], row['id'], index],
        );
        for (final asset in target['assets'] as List) {
          _db.execute(
            "INSERT INTO journal_dependencies VALUES (?,?,'asset',?)",
            [row['id'], index, asset],
          );
        }
      }
    }
    // Also repair databases whose targets were migrated without file refs.
    _db.execute(r"""
      INSERT INTO journal_dependencies(transaction_id,step,kind,reference)
      SELECT transaction_id,step,'file',path FROM (
        SELECT t.transaction_id,t.step,f.value AS path
        FROM journal_targets t,json_each(t.expected,'$.fileRefs') f
        UNION
        SELECT s.transaction_id,s.step,f.key AS path
        FROM journal_steps s,json_each(s.before_snap,'$.files') f
        WHERE s.sequence=(SELECT min(sequence) FROM journal_steps
          WHERE transaction_id=s.transaction_id AND step=s.step)
      ) AS originals
      WHERE NOT EXISTS (SELECT 1 FROM journal_dependencies d
        WHERE d.transaction_id=originals.transaction_id AND d.step=originals.step
          AND d.kind='file' AND d.reference=originals.path)
    """);
  });

  /// Serializes capture with recovery on open and resource removal.
  Future<T> journalCapture<T>(
    String id,
    String plan,
    Future<T> Function() action,
  ) => _locked(staging, () async {
    _db.execute('INSERT INTO journal_transactions VALUES (?, ?, ?, ?)', [
      id,
      'capturing',
      plan,
      DateTime.now().millisecondsSinceEpoch,
    ]);
    try {
      return await action();
    } catch (_) {
      _db.execute(
        "UPDATE journal_transactions SET state='failed' WHERE id=? AND state='capturing'",
        [id],
      );
      rethrow;
    }
  });

  void journalPrepare(
    String id,
    List<
      ({
        String target,
        String expected,
        String before,
        Set<String> assets,
        Set<String> files,
      })
    >
    steps,
  ) => _transaction(() {
    if (journalRead(id).state != 'capturing' || steps.isEmpty) {
      throw StateError('日志未开始');
    }
    for (final (index, s) in steps.indexed) {
      _db.execute('INSERT INTO journal_targets VALUES (?,?,?)', [
        id,
        index,
        s.expected,
      ]);
      _append(id, index, s.target, s.before, null, 'captured');
      for (final ref in s.assets) {
        resolve(ref);
        _db.execute("INSERT INTO journal_dependencies VALUES (?,?,'asset',?)", [
          id,
          index,
          ref,
        ]);
      }
      for (final ref in s.files) {
        _db.execute("INSERT INTO journal_dependencies VALUES (?,?,'file',?)", [
          id,
          index,
          ref,
        ]);
      }
    }
    _db.execute("UPDATE journal_transactions SET state='prepared' WHERE id=?", [
      id,
    ]);
  });

  void _append(
    String id,
    int step,
    String target,
    String before,
    String? after,
    String state,
  ) {
    _db.execute(
      'INSERT INTO journal_steps(transaction_id, step, target, before_snap, after_snap, state) VALUES (?, ?, ?, ?, ?, ?)',
      [id, step, target, before, after, state],
    );
  }

  ({String state, String plan, List<Map<String, Object?>> steps}) journalRead(
    String id,
  ) {
    final rows = _db.select(
      'SELECT state,plan FROM journal_transactions WHERE id=?',
      [id],
    );
    if (rows.isEmpty) throw StateError('未知事务');
    final steps = _db.select(
      """
      SELECT s.*,t.expected FROM journal_targets t JOIN journal_steps s
      ON s.sequence=(SELECT max(sequence) FROM journal_steps
        WHERE transaction_id=t.transaction_id AND step=t.step)
      WHERE t.transaction_id=? ORDER BY t.step
    """,
      [id],
    );
    return (
      state: rows.single['state'] as String,
      plan: rows.single['plan'] as String,
      steps: steps,
    );
  }

  void journalMark(String id, int index, String state, String? after) =>
      _transaction(() {
        final record = journalRead(id);
        final steps = record.steps;
        if (index < 0 ||
            index >= steps.length ||
            steps[index]['step'] != index ||
            {'capturing', 'restored'}.contains(record.state)) {
          throw StateError('无效事务或步骤');
        }
        final row = steps[index];
        final allowed = switch (row['state']) {
          'captured' => {'started', 'failed', 'restored', 'conflict'},
          'started' => {'applied', 'failed', 'restored', 'conflict'},
          'applied' => {'verified', 'failed', 'restored', 'conflict'},
          'verified' => {'restored', 'conflict', 'failed'},
          'failed' || 'conflict' => {'restored'},
          _ => <String>{},
        };
        if (row['state'] != 'captured') {
          allowed.add('restoring');
        }
        if (row['state'] == 'restoring') {
          allowed.addAll({'failed', 'conflict', 'restored'});
        }
        if (!allowed.contains(state) ||
            (state == 'applied' && after == null) ||
            (state == 'started' && after != null) ||
            ({'failed', 'conflict'}.contains(record.state) &&
                {'started', 'applied', 'verified'}.contains(state))) {
          throw StateError('非法日志状态转换');
        }
        _append(
          id,
          index,
          row['target'] as String,
          row['before_snap'] as String,
          after ?? row['after_snap'] as String?,
          state,
        );
        final states = {
          for (final (i, s) in steps.indexed) i == index ? state : s['state'],
        };
        final total = states.contains('conflict')
            ? 'conflict'
            : states.contains('failed')
            ? 'failed'
            : states.length == 1
            ? states.single
            : 'in_progress';
        _db.execute('UPDATE journal_transactions SET state=? WHERE id=?', [
          total,
          id,
        ]);
      });
  List<String> journalHistory() => [
    for (final r in _db.select(
      'SELECT id FROM journal_transactions ORDER BY rowid DESC',
    ))
      r['id'] as String,
  ];
  List<String> pendingJournalIds() => [
    for (final row in _db.select("""
      SELECT t.id FROM journal_transactions AS t
      WHERE t.state NOT IN ('verified','restored')
        AND EXISTS (SELECT 1 FROM journal_targets AS a JOIN journal_steps AS s
          ON s.transaction_id=a.transaction_id AND s.step=a.step
          WHERE a.transaction_id=t.id)
      ORDER BY t.rowid DESC
    """))
      row['id'] as String,
  ];
  Set<String> released(String id, int step) => {
    for (final r in _db.select(
      'SELECT module FROM journal_releases WHERE id=? AND step=?',
      [id, step],
    ))
      r['module'] as String,
  };
  void releaseOwners(String id, int step, Set<String> owners) =>
      _transaction(() {
        for (final owner in owners) {
          _db.execute('INSERT OR IGNORE INTO journal_releases VALUES (?,?,?)', [
            id,
            step,
            owner,
          ]);
        }
      });
  void forgetJournal(String id) {
    _db.execute(
      "DELETE FROM journal_transactions WHERE id=? AND (state='restored' OR (state='failed' AND NOT EXISTS(SELECT 1 FROM journal_steps WHERE transaction_id=?)))",
      [id, id],
    );
  }

  Future<List<String>> journalUnfinished() async => [
    for (final row in _db.select(
      "SELECT id FROM journal_transactions WHERE state NOT IN ('verified','restored','conflict','failed') ORDER BY created",
    ))
      row['id'] as String,
  ];

  void close() => _db.close();
}

class _PreparedResource {
  const _PreparedResource(
    this.temporary,
    this.id,
    this.name,
    this.extension,
    this.kind,
    this.size,
  );

  final File temporary;
  final String id, name, extension, kind;
  final int size;
}

class _DigestSink implements Sink<Digest> {
  const _DigestSink(this.receive);
  final void Function(Digest) receive;

  @override
  void add(Digest data) => receive(data);
  @override
  void close() {}
}

Future<void> validateLibraryResource(File file) async {
  if (isLinkedImportPath(file.path)) {
    throw const LibraryImportException(ImportStatus.unsupported);
  }
  final extension = p.extension(file.path).replaceFirst('.', '').toLowerCase();
  final length = await file.length();
  if (length <= 0 || length > maxResourceBytes) throw _corrupt;
  await _validate(file, extension, length, decode: true);
}

Future<void> _validate(
  File file,
  String extension,
  int size, {
  required bool decode,
}) async {
  final reader = await file.open();
  try {
    final header = ByteData.sublistView(await reader.read(12));
    bool magic(int offset, String signature) =>
        header.lengthInBytes >= offset + signature.length &&
        signature.codeUnits.indexed.every(
          (entry) => header.getUint8(offset + entry.$1) == entry.$2,
        );
    final valid = switch (extension) {
      'png' =>
        header.lengthInBytes >= 12 &&
            header.getUint32(0) == 0x89504e47 &&
            header.getUint32(4) == 0x0d0a1a0a,
      'jpg' || 'jpeg' =>
        header.lengthInBytes == 12 &&
            header.getUint16(0) == 0xffd8 &&
            header.getUint8(2) == 0xff,
      'cur' || 'ico' =>
        header.lengthInBytes == 12 &&
            header.getUint32(0) ==
                (extension == 'cur' ? 0x00000200 : 0x00000100),
      'ani' || 'wav' =>
        magic(0, 'RIFF') &&
            magic(8, extension == 'ani' ? 'ACON' : 'WAVE') &&
            header.getUint32(4, Endian.little) == size - 8,
      _ => false,
    };
    if (!valid) throw _corrupt;
    if (extension == 'cur' || extension == 'ico') {
      final count = header.getUint16(4, Endian.little);
      final tableEnd = 6 + count * 16;
      if (count == 0 || tableEnd > size) throw _corrupt;

      for (var i = 0; i < count; i++) {
        await reader.setPosition(6 + i * 16);
        final entry = ByteData.sublistView(await reader.read(16));
        if (entry.lengthInBytes != 16) throw _corrupt;
        final offset = entry.getUint32(12, Endian.little);
        final length = entry.getUint32(8, Endian.little);
        if (offset < tableEnd || length < 12 || offset + length > size) {
          throw _corrupt;
        }
        final width = entry.getUint8(0);
        final height = entry.getUint8(1);
        await _validateIconImage(
          reader,
          offset,
          length,
          width == 0 ? 256 : width,
          height == 0 ? 256 : height,
          decode: decode,
        );
      }
    }
    if (extension == 'wav' || extension == 'ani') {
      final requiredChunks = extension == 'wav'
          ? {'fmt ', 'data'}
          : {'anih', 'LIST'};
      var position = 12;
      int? sampleAlignment;
      int? audioLength;
      while (position < size) {
        await reader.setPosition(position);
        final chunk = await reader.read(8);
        if (chunk.length != 8) throw _corrupt;
        final name = String.fromCharCodes(chunk.take(4));
        final length = ByteData.sublistView(chunk).getUint32(4, Endian.little);
        position += 8 + length + (length.isOdd ? 1 : 0);
        if (position > size ||
            (name == 'fmt ' && length < 16) ||
            (name == 'anih' && length < 36)) {
          throw _corrupt;
        }
        if (extension == 'wav' && name == 'fmt ') {
          if (!requiredChunks.contains(name)) throw _corrupt;
          sampleAlignment = await _validateWaveFormat(reader, length);
        }
        if (extension == 'wav' && name == 'data') {
          if (audioLength != null) throw _corrupt;
          audioLength = length;
        }
        if (length > 0) requiredChunks.remove(name);
      }
      if (requiredChunks.isNotEmpty ||
          (sampleAlignment != null && audioLength! % sampleAlignment != 0)) {
        throw _corrupt;
      }
    }
  } finally {
    await reader.close();
  }
  if (decode && extension == 'png') {
    final bytes = await file.readAsBytes();
    if (bytes.length != size) throw _corrupt;
    await _checkPng(bytes);
    await _validateImage(await ui.ImmutableBuffer.fromUint8List(bytes));
  } else if (decode && resourceKinds[extension] == 'image') {
    await _validateImage(await ui.ImmutableBuffer.fromFilePath(file.path));
  }
}

const _corrupt = LibraryImportException(ImportStatus.corrupt);

Future<void> _checkPng(Uint8List bytes) async {
  final valid = bytes.length > 128 * 1024
      ? await compute(validPngChunks, bytes)
      : validPngChunks(bytes);
  if (!valid) throw _corrupt;
}

Future<void> _validateImage(
  ui.ImmutableBuffer buffer, {
  int? width,
  int? height,
}) async {
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (descriptor.width > 8192 ||
          descriptor.height > 8192 ||
          descriptor.width * descriptor.height > 32 * 1024 * 1024 ||
          (width != null && descriptor.width != width) ||
          (height != null && descriptor.height != height)) {
        throw _corrupt;
      }
      final codec = await descriptor.instantiateCodec();
      try {
        final frame = await codec.getNextFrame();
        frame.image.dispose();
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } on Exception {
    throw _corrupt;
  } finally {
    buffer.dispose();
  }
}

Future<void> _validateIconImage(
  RandomAccessFile reader,
  int offset,
  int length,
  int width,
  int height, {
  required bool decode,
}) async {
  await reader.setPosition(offset);
  final header = ByteData.sublistView(
    await reader.read(length < 40 ? length : 40),
  );
  if (header.lengthInBytes < 12) throw _corrupt;
  if (header.getUint32(0) == 0x89504e47 && header.getUint32(4) == 0x0d0a1a0a) {
    // Signature, IHDR with CRC, IDAT, and IEND need at least 57 bytes.
    if (length < 57 ||
        header.lengthInBytes < 24 ||
        header.getUint32(8) != 13 ||
        header.getUint32(12) != 0x49484452 ||
        header.getUint32(16) != width ||
        header.getUint32(20) != height) {
      throw _corrupt;
    }
    if (decode) {
      await reader.setPosition(offset);
      final bytes = await reader.read(length);
      if (bytes.length != length) throw _corrupt;
      await _checkPng(bytes);
      await _validateImage(
        await ui.ImmutableBuffer.fromUint8List(bytes),
        width: width,
        height: height,
      );
    }
    return;
  }

  const little = Endian.little;
  final headerSize = header.getUint32(0, little);
  final core = headerSize == 12;
  if (!{12, 40, 52, 56, 108, 124}.contains(headerSize) ||
      headerSize > length ||
      (!core && header.lengthInBytes < 40)) {
    throw _corrupt;
  }
  final bitmapWidth = core
      ? header.getUint16(4, little)
      : header.getInt32(4, little);
  final bitmapHeight = core
      ? header.getUint16(6, little)
      : header.getInt32(8, little);
  final planes = header.getUint16(core ? 8 : 12, little);
  final bits = header.getUint16(core ? 10 : 14, little);
  final compression = core ? 0 : header.getUint32(16, little);
  if (bitmapWidth != width ||
      bitmapHeight.abs() != height * 2 ||
      planes != 1 ||
      !{1, 4, 8, 16, 24, 32}.contains(bits) ||
      (compression != 0 && (compression != 3 || (bits != 16 && bits != 32)))) {
    throw _corrupt;
  }
  final paletteSize = core ? 0 : header.getUint32(32, little);
  final paletteEntries = paletteSize == 0 && bits <= 8
      ? 1 << bits
      : paletteSize;
  if (bits <= 8 && paletteEntries > 1 << bits) throw _corrupt;
  final masks = compression == 3 && headerSize == 40 ? 12 : 0;
  final pixelOffset = headerSize + masks + paletteEntries * (core ? 3 : 4);
  final imageBytes = ((width * bits + 31) ~/ 32) * 4 * height;
  final maskBytes = ((width + 31) ~/ 32) * 4 * height;
  if (length < pixelOffset + imageBytes + (bits == 32 ? 0 : maskBytes)) {
    throw _corrupt;
  }
}

Future<int?> _validateWaveFormat(RandomAccessFile reader, int length) async {
  const little = Endian.little;
  final header = ByteData.sublistView(
    await reader.read(length < 40 ? length : 40),
  );
  if (length < 16 ||
      length == 17 ||
      header.lengthInBytes != (length < 40 ? length : 40)) {
    throw _corrupt;
  }
  final format = header.getUint16(0, little);
  final channels = header.getUint16(2, little);
  final sampleRate = header.getUint32(4, little);
  final byteRate = header.getUint32(8, little);
  final alignment = header.getUint16(12, little);
  final bits = header.getUint16(14, little);
  final extra = length >= 18 ? header.getUint16(16, little) : 0;
  if (format == 0 ||
      channels == 0 ||
      sampleRate == 0 ||
      byteRate == 0 ||
      alignment == 0 ||
      (length >= 18 && extra > length - 18)) {
    throw _corrupt;
  }
  if (format == 0xfffe && (extra < 22 || header.lengthInBytes < 40)) {
    throw _corrupt;
  }
  final sampleFormat = format == 0xfffe ? header.getUint16(24, little) : format;
  if (sampleFormat == 0) throw _corrupt;
  if (sampleFormat != 1 && sampleFormat != 3) return null;
  if (bits == 0 ||
      (sampleFormat == 3 && bits != 32 && bits != 64) ||
      alignment != channels * ((bits + 7) ~/ 8) ||
      byteRate != sampleRate * alignment) {
    throw _corrupt;
  }
  return alignment;
}
