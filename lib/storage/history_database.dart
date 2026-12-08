import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show listEquals;

const historySchemaVersion = 1;

typedef _PageChildren = Map<String, Map<String, List<QueryRow>>>;

typedef HistoryData = ({
  List<Map<String, dynamic>> sessions,
  Map<String, dynamic> state,
  int revision,
  List<String> damagedIds,
});

class HistoryDatabase extends GeneratedDatabase {
  HistoryDatabase(super.executor);
  @override
  int get schemaVersion => historySchemaVersion;
  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];

  static const _pageSize = 32;
  static const _entities = [
    'messages',
    'reply_versions',
    'citations',
    'attachment_metadata',
  ];
  static const _citationFields = {
    'webCitations',
    'projectCitations',
    'messageQuotes',
    'classroomQuotes',
    'contextManifest',
    'classroomInput',
    'classroomManifest',
    'classroomCoverage',
    'classroomEvidence',
    'requestEvidence',
  };
  static const _attachmentFields = {
    'attachments',
    'attachmentImages',
    'attachmentBlockLabels',
    'sentAttachments',
  };

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (_) async {
      await customStatement(
        'CREATE TABLE history_state (id INTEGER PRIMARY KEY '
        'CHECK(id = 1), revision INTEGER NOT NULL, body BLOB NOT NULL)',
      );
      await customStatement(
        'CREATE TABLE sessions (owner BLOB PRIMARY KEY, '
        'ordinal INTEGER NOT NULL, body BLOB NOT NULL) WITHOUT ROWID',
      );
      await customStatement(
        'CREATE INDEX session_order ON sessions (ordinal, owner)',
      );
      for (final entity in _entities) {
        await customStatement(
          'CREATE TABLE $entity (owner BLOB NOT NULL '
          'REFERENCES sessions(owner) ON DELETE CASCADE, '
          'message INTEGER NOT NULL, version INTEGER NOT NULL, '
          'body BLOB NOT NULL, fingerprint BLOB NOT NULL, '
          'PRIMARY KEY(owner, message, version)) WITHOUT ROWID',
        );
      }
    },
    onUpgrade: (_, from, to) async {
      throw StateError('Unsupported history database version $from');
    },
    beforeOpen: (details) async {
      if (details.versionNow != schemaVersion) {
        throw StateError('Unsupported history database version');
      }
      await customStatement('PRAGMA foreign_keys = ON');
      await customStatement('PRAGMA temp_store = MEMORY');
      await customStatement('PRAGMA journal_mode = WAL');
      await customStatement('PRAGMA synchronous = FULL');
    },
  );

  final _aes = AesGcm.with256bits();
  final _mac = Hmac.sha256();
  final _derived = Expando<Future<(SecretKey, SecretKey)>>();

  Future<(SecretKey, SecretKey)> _keys(SecretKey deviceKey) =>
      _derived[deviceKey] ??= _derive(deviceKey);

  Future<(SecretKey, SecretKey)> _derive(SecretKey key) async {
    final material = await Hkdf(hmac: _mac, outputLength: 64).deriveKey(
      secretKey: key,
      nonce: List<int>.filled(32, 0),
      info: utf8.encode('glassseek/drift/v1'),
    );
    final bytes = await material.extractBytes();
    return (SecretKey(bytes.sublist(0, 32)), SecretKey(bytes.sublist(32)));
  }

  Future<Uint8List> _owner(SecretKey key, String id) async =>
      Uint8List.fromList(
        (await _mac.calculateMac(
          utf8.encode('glassseek/owner/v1/$id'),
          secretKey: (await _keys(key)).$2,
        )).bytes,
      );

  List<int> _aad(String table, List<int> owner, int message, int version) =>
      utf8.encode(
        'glassseek/history/1/$table/${base64Encode(owner)}/$message/$version',
      );

  Future<Uint8List> _seal(
    SecretKey key,
    Object value,
    String table,
    List<int> owner,
    int message,
    int version,
  ) async => (await _aes.encrypt(
    utf8.encode(jsonEncode(value)),
    secretKey: (await _keys(key)).$1,
    aad: _aad(table, owner, message, version),
  )).concatenation();

  Future<Map<String, dynamic>> _open(
    SecretKey key,
    Uint8List body,
    String table,
    List<int> owner,
    int message,
    int version,
  ) async =>
      jsonDecode(
            utf8.decode(
              await _aes.decrypt(
                SecretBox.fromConcatenation(
                  body,
                  nonceLength: 12,
                  macLength: 16,
                ),
                secretKey: (await _keys(key)).$1,
                aad: _aad(table, owner, message, version),
              ),
            ),
          )
          as Map<String, dynamic>;

  Future<QueryRow?> _state() => customSelect(
    'SELECT revision, body FROM history_state WHERE id = 1',
  ).getSingleOrNull();

  Future<bool> get initialized async => await _state() != null;

  Future<HistoryData?> read(SecretKey key) => transaction(() => _read(key));

  Future<HistoryData?> _read(SecretKey key) async {
    final state = await _state();
    if (state == null) return null;
    final revision = state.read<int>('revision');
    final metadata = await _open(
      key,
      state.read<Uint8List>('body'),
      'history_state',
      const [],
      revision,
      0,
    );
    final order = (metadata['order'] as List).cast<String>();
    final sessions = <Map<String, dynamic>>[];
    final damaged = <String>[];
    for (var start = 0; start < order.length; start += _pageSize) {
      final end = (start + _pageSize).clamp(0, order.length);
      final rows = await customSelect(
        'SELECT owner, ordinal, body FROM sessions WHERE ordinal >= ? '
        'AND ordinal < ? ORDER BY ordinal, owner',
        variables: [Variable(start), Variable(end)],
      ).get();
      final children = await _readPageChildren(rows);
      final byOrdinal = <int, List<QueryRow>>{};
      for (final row in rows) {
        (byOrdinal[row.read<int>('ordinal')] ??= []).add(row);
      }
      for (var index = start; index < end; index++) {
        final id = order[index];
        try {
          final session = await _readSession(
            key,
            byOrdinal[index]!.single,
            children,
          );
          if (session['id'] != id)
            throw const FormatException('Session order mismatch');
          sessions.add(session);
        } on Object {
          damaged.add(id);
        }
      }
    }
    if (damaged.isNotEmpty && sessions.isEmpty) {
      throw const FormatException('No readable history records');
    }
    return (
      sessions: sessions,
      state: metadata,
      revision: revision,
      damagedIds: damaged,
    );
  }

  Future<List<Map<String, dynamic>>> readPage(
    SecretKey key, {
    required int start,
    required int limit,
  }) {
    RangeError.checkNotNegative(start);
    RangeError.checkValueInInterval(limit, 1, 128);
    return transaction(() async {
      final rows = await customSelect(
        'SELECT owner, body FROM sessions WHERE ordinal >= ? '
        'ORDER BY ordinal, owner LIMIT ?',
        variables: [Variable(start), Variable(limit)],
      ).get();
      final children = await _readPageChildren(rows);
      return [for (final row in rows) await _readSession(key, row, children)];
    });
  }

  Future<_PageChildren> _readPageChildren(List<QueryRow> parents) async {
    if (parents.isEmpty) return {};
    // Owner keys are already HMAC values. SQLite binds only those keys and
    // returns ciphertext for the selected page in one query per entity.
    final owners = [
      for (final row in parents) Variable(row.read<Uint8List>('owner')),
    ];
    final placeholders = List.filled(owners.length, '?').join(', ');
    final grouped = <String, Map<String, List<QueryRow>>>{};
    for (final entity in _entities) {
      final children = await customSelect(
        'SELECT owner, message, version, body FROM $entity WHERE owner IN ($placeholders)',
        variables: owners,
      ).get();
      for (final child in children) {
        final owner = base64Encode(child.read<Uint8List>('owner'));
        final entities = grouped[owner] ??= {};
        (entities[entity] ??= []).add(child);
      }
    }
    return grouped;
  }

  Future<Map<String, dynamic>> _readSession(
    SecretKey key,
    QueryRow row,
    _PageChildren page,
  ) async {
    final owner = row.read<Uint8List>('owner');
    final session = await _open(
      key,
      row.read<Uint8List>('body'),
      'sessions',
      owner,
      -1,
      -1,
    );
    final layout = (session.remove('_layout') as List).cast<List>();
    final messages = <Map<String, dynamic>>[];
    final groups = <String, Map<(int, int), Map<String, dynamic>>>{};
    final children = page.remove(base64Encode(owner));
    for (final entity in _entities) {
      final values = <(int, int), Map<String, dynamic>>{};
      for (final child in children?[entity] ?? const <QueryRow>[]) {
        final m = child.read<int>('message'), v = child.read<int>('version');
        values[(m, v)] = await _open(
          key,
          child.read<Uint8List>('body'),
          entity,
          owner,
          m,
          v,
        );
      }
      groups[entity] = values;
    }
    for (final (m, versions) in layout.indexed) {
      final current = groups['messages']!.remove((m, -1));
      if (current == null) throw const FormatException('Message is missing');
      _restoreDetails(groups, m, -1, versions.first as int, current);
      final previous = <Map<String, dynamic>>[];
      for (var v = 0; v < versions.length - 1; v++) {
        final reply = groups['reply_versions']!.remove((m, v));
        if (reply == null) throw const FormatException('Reply is missing');
        _restoreDetails(groups, m, v, versions[v + 1] as int, reply);
        previous.add(reply);
      }
      if (previous.isNotEmpty) current['previousReplies'] = previous;
      messages.add(current);
    }
    if (groups.values.any((rows) => rows.isNotEmpty)) {
      throw const FormatException('Unexpected history rows');
    }
    return session..['messages'] = messages;
  }

  void _restoreDetails(
    Map<String, Map<(int, int), Map<String, dynamic>>> groups,
    int m,
    int v,
    int mask,
    Map<String, dynamic> value,
  ) {
    for (final (index, table) in ['citations', 'attachment_metadata'].indexed) {
      final detail = groups[table]!.remove((m, v));
      if ((detail != null) != ((mask & (1 << index)) != 0)) {
        throw const FormatException('History details mismatch');
      }
      if (detail != null) value.addAll(detail);
    }
  }

  Future<int> write(
    SecretKey key, {
    required int expectedRevision,
    required List<String> ids,
    required Map<String, String> snapshots,
    required Map<String, dynamic> state,
    bool verify = false,
  }) => transaction(() async {
    final stored = await _state();
    final current = stored?.read<int>('revision') ?? 0;
    if (current != expectedRevision) throw StateError('Storage changed');
    final oldOrder = stored == null
        ? const <String>[]
        : ((await _open(
                    key,
                    stored.read<Uint8List>('body'),
                    'history_state',
                    const [],
                    current,
                    0,
                  ))['order']
                  as List)
              .cast<String>();
    final oldIds = oldOrder.toSet();
    final newIds = ids.toSet();
    for (final (ordinal, id) in ids.indexed) {
      if (snapshots[id] case final snapshot?) {
        await _writeSession(
          key,
          await _owner(key, id),
          ordinal,
          jsonDecode(snapshot) as Map<String, dynamic>,
        );
      } else if (!oldIds.contains(id)) {
        throw StateError('Missing session snapshot');
      } else if (ordinal >= oldOrder.length || oldOrder[ordinal] != id) {
        final count = await customUpdate(
          'UPDATE sessions SET ordinal = ? WHERE owner = ?',
          variables: [Variable(ordinal), Variable(await _owner(key, id))],
        );
        if (count != 1) throw StateError('Session record is missing');
      }
    }
    for (final id in oldIds.difference(newIds)) {
      await customStatement('DELETE FROM sessions WHERE owner = ?', [
        await _owner(key, id),
      ]);
    }
    final revision = current + 1;
    await customStatement(
      'INSERT OR REPLACE INTO history_state VALUES (1, ?, ?)',
      [
        revision,
        await _seal(
          key,
          {...state, 'order': ids},
          'history_state',
          const [],
          revision,
          0,
        ),
      ],
    );
    if (verify) {
      final result = (await _read(key))!;
      if (result.damagedIds.isNotEmpty ||
          !_sameJson(result.state, {...state, 'order': ids})) {
        throw const FormatException(
          'Migrated history metadata verification failed',
        );
      }
      for (final session in result.sessions) {
        if (!_sameJson(session, jsonDecode(snapshots[session['id']]!))) {
          throw const FormatException('Migrated history verification failed');
        }
      }
    }
    return revision;
  });

  Future<void> _writeSession(
    SecretKey key,
    Uint8List owner,
    int ordinal,
    Map<String, dynamic> session,
  ) async {
    final messages = (session.remove('messages') as List)
        .cast<Map<String, dynamic>>();
    final layout = <List<int>>[];
    final details = <(String, int, int, Map<String, dynamic>)>[];
    for (final (m, message) in messages.indexed) {
      final versions = (message.remove('previousReplies') as List?) ?? const [];
      layout.add([
        for (final (v, body) in <Map<String, dynamic>>[
          message,
          ...versions.cast<Map<String, dynamic>>(),
        ].indexed)
          _extract(details, m, v - 1, body),
      ]);
    }
    await customStatement(
      'INSERT INTO sessions VALUES (?, ?, ?) ON CONFLICT(owner) DO UPDATE '
      'SET ordinal=excluded.ordinal, body=excluded.body',
      [
        owner,
        ordinal,
        await _seal(
          key,
          {...session, '_layout': layout},
          'sessions',
          owner,
          -1,
          -1,
        ),
      ],
    );
    for (final entity in _entities) {
      final old = <(int, int), Uint8List>{};
      final rows = await customSelect(
        'SELECT message, version, fingerprint FROM $entity WHERE owner = ?',
        variables: [Variable(owner)],
      ).get();
      for (final row in rows) {
        old[(row.read<int>('message'), row.read<int>('version'))] = row
            .read<Uint8List>('fingerprint');
      }
      for (final (table, m, v, value) in details) {
        if (table != entity) continue;
        final aad = _aad(table, owner, m, v);
        final body = utf8.encode(jsonEncode(value));
        // Domain and row binding prevent this change detector from becoming a
        // cross-row content index. Only changed values are encrypted and written.
        final input = BytesBuilder(copy: false)
          ..add(utf8.encode('fingerprint-v1/'))
          ..add(aad)
          ..addByte(0)
          ..add(body);
        final tag = Uint8List.fromList(
          (await _mac.calculateMac(
            input.takeBytes(),
            secretKey: (await _keys(key)).$2,
          )).bytes,
        );
        if (listEquals(old.remove((m, v)), tag)) continue;
        final encrypted = await _aes.encrypt(
          body,
          secretKey: (await _keys(key)).$1,
          aad: aad,
        );
        await customStatement(
          'INSERT INTO $table VALUES (?, ?, ?, ?, ?) ON CONFLICT(owner, message, version) '
          'DO UPDATE SET body=excluded.body, fingerprint=excluded.fingerprint',
          [owner, m, v, encrypted.concatenation(), tag],
        );
      }
      for (final (m, v) in old.keys) {
        await customStatement(
          'DELETE FROM $entity WHERE owner = ? AND message = ? AND version = ?',
          [owner, m, v],
        );
      }
    }
  }

  int _extract(
    List<(String, int, int, Map<String, dynamic>)> rows,
    int m,
    int v,
    Map<String, dynamic> value,
  ) {
    var mask = 0;
    for (final (index, (table, fields)) in [
      ('citations', _citationFields),
      ('attachment_metadata', _attachmentFields),
    ].indexed) {
      final detail = <String, dynamic>{
        for (final field in fields)
          if (value.containsKey(field)) field: value.remove(field),
      };
      if (detail.isNotEmpty) {
        mask |= 1 << index;
        rows.add((table, m, v, detail));
      }
    }
    rows.add((v < 0 ? 'messages' : 'reply_versions', m, v, value));
    return mask;
  }

  static bool _sameJson(Object? a, Object? b) => switch ((a, b)) {
    (final Map x, final Map y) =>
      x.length == y.length &&
          x.keys.every(
            (key) => y.containsKey(key) && _sameJson(x[key], y[key]),
          ),
    (final List x, final List y) =>
      x.length == y.length &&
          x.indexed.every((pair) => _sameJson(pair.$2, y[pair.$1])),
    _ => a == b,
  };
}
