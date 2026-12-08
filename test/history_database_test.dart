import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/screens/history_sheet.dart';
import 'package:deepseek_glass/storage/history_database.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  test(
    'v3 migration preserves rollback source, restarts and pages encrypted rows',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'glassseek-drift-test-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/history.sqlite');
      const sessionCount = 500;
      final previous = ReplyVersion.freeze(
        ChatMessage(
          id: 'first-reply',
          role: 'assistant',
          versionId: 'first-version',
          content: '私密历史回复检索-Marker',
          attachments: const ['历史附件-Origin.TXT'],
        ),
      );
      final sessions = List.generate(
        sessionCount,
        (index) => ChatSession(
          id: 'private-conversation-$index',
          name: 'Private-title-marker-$index',
          messages: [
            ChatMessage(
              role: 'user',
              content: 'Private-body-marker-$index',
              attachments: const ['Private-file-marker.txt'],
            ),
            ChatMessage(
              id: 'first-reply',
              role: 'assistant',
              content: 'Current response $index',
              previousReplies: [previous],
            ),
          ],
        ),
      );
      final legacy = LocalStore()
        ..draftSnapshots = {
          sessions.first.id: DraftSnapshot(text: 'Private-draft-marker'),
        }
        ..readingOffsets = {sessions.first.id: 27};
      await legacy.saveSessions(sessions, sessions[90].id);
      final prefs = await SharedPreferences.getInstance();
      final original = {for (final key in prefs.getKeys()) key: prefs.get(key)};
      final queries = _SelectCount();
      final db = HistoryDatabase(NativeDatabase(file).interceptWith(queries));
      final store = LocalStore(database: db);
      expect(await db.initialized, isFalse);
      await db.customStatement(
        "CREATE TRIGGER interrupt_migration BEFORE INSERT ON sessions "
        "WHEN NEW.ordinal = 8 BEGIN SELECT RAISE(ABORT, 'injected fault'); END",
      );
      await expectLater(store.readSessions(), throwsA(anything));
      expect(await db.initialized, isFalse);
      final remaining = await db
          .customSelect('SELECT count(*) AS total FROM sessions')
          .getSingle();
      expect(remaining.read<int>('total'), 0);
      expect({
        for (final key in prefs.getKeys()) key: prefs.get(key),
      }, original);
      await db.customStatement('DROP TRIGGER interrupt_migration');
      final loaded = await store.retryRecovery();
      expect(loaded.activeId, sessions[90].id);
      expect(
        loaded.sessions.map((session) => session.id),
        sessions.map((session) => session.id),
      );
      expect(
        store.draftSnapshots[sessions.first.id]?.text,
        'Private-draft-marker',
      );
      expect(store.readingOffsets[sessions.first.id], 27);
      final matches = HistoryIndex()..update(loaded.sessions);
      for (final term in [
        '历',
        '历史',
        '历史回复检索',
        'mArKeR',
        'private-FILE-MARKER',
        '历史附件-origin.txt',
      ]) {
        expect(matches.matches(HistoryFilter.chats, term).length, sessionCount);
      }
      expect(matches.matches(HistoryFilter.chats, '历史不存在'), isEmpty);
      expect(matches.matches(HistoryFilter.favorites, '历'), isEmpty);
      for (final (table, count) in [
        ('sessions', sessionCount),
        ('messages', sessionCount * 2),
        ('reply_versions', sessionCount),
        ('attachment_metadata', sessionCount * 2),
      ]) {
        final row = await db
            .customSelect('SELECT count(*) AS total FROM $table')
            .getSingle();
        expect(row.read<int>('total'), count);
      }

      // A clean, cold reopen uses 16 pages and four child queries per page.
      queries.total = 0;
      final stopwatch = Stopwatch()..start();
      final cold = await store.retryRecovery();
      expect(cold.sessions.length, sessionCount);
      expect(queries.total, 82);
      // Keep the timing informative and the query count deterministic.
      print(
        'Cold storage read: ${cold.sessions.length} sessions, '
        '${queries.total} SELECTs, ${stopwatch.elapsedMilliseconds} ms',
      );

      // Inspect both main and WAL bytes while the connection is live.
      expect(await File('${file.path}-wal').exists(), isTrue);
      for (final entity in directory.listSync().whereType<File>()) {
        final content = latin1.decode(await entity.readAsBytes());
        for (final marker in [
          'Private-title-marker',
          'Private-body-marker',
          'Private-file-marker',
          'Private-draft-marker',
          'private-conversation-',
          latin1.decode(utf8.encode('私密历史回复检索-Marker')),
        ]) {
          expect(content, isNot(contains(marker)));
        }
      }
      expect({
        for (final key in prefs.getKeys()) key: prefs.get(key),
      }, original);
      await db.customStatement(
        'UPDATE messages SET body = zeroblob(length(body)) WHERE owner = '
        '(SELECT owner FROM sessions WHERE ordinal = 0)',
      );
      final encodedKey = (await const FlutterSecureStorage().read(
        key: 'glassseek_history_aes_key_v2',
      ))!;
      queries.total = 0;
      final page = await db.readPage(
        SecretKey(base64Decode(encodedKey)),
        start: 100,
        limit: 8,
      );
      expect(queries.total, 5);
      expect(
        page.map((session) => session['id']),
        sessions.sublist(100, 108).map((session) => session.id),
      );
      final recovered = await store.retryRecovery();
      expect(recovered.sessions.length, sessions.length - 1);
      expect(store.recoveryIssues.single.sessionId, sessions.first.id);
      await expectLater(
        store.saveSessions(recovered.sessions, recovered.activeId!),
        throwsStateError,
      );
      await store.close();

      final reopened = LocalStore(
        database: HistoryDatabase(NativeDatabase(file)),
      );
      expect(
        (await reopened.readSessions()).sessions.length,
        sessions.length - 1,
      );
      await reopened.close();
    },
  );

  test(
    'parallel checkpoint queue persists both dirty sessions and rejects stale writers',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'glassseek-checkpoints-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/history.sqlite');
      final first = LocalStore(database: HistoryDatabase(NativeDatabase(file)));
      final stale = LocalStore(database: HistoryDatabase(NativeDatabase(file)));
      final a = ChatSession(
        id: 'one',
        messages: [ChatMessage(role: 'assistant', content: '')],
      );
      final b = ChatSession(
        id: 'two',
        messages: [ChatMessage(role: 'assistant', content: '')],
      );
      await first.saveSessions([a, b], a.id);
      await stale.readSessions();
      a.messages.single.content = 'One checkpoint';
      first.dirtySessionIds = {a.id};
      final queuedA = first.saveSessions([a, b], a.id);
      b.messages.single.content = 'Two checkpoint';
      first.dirtySessionIds = {b.id};
      final queuedB = first.saveSessions([a, b], b.id);
      await Future.wait([queuedA, queuedB]);
      await expectLater(stale.saveSessions([a], a.id), throwsStateError);
      await stale.close();
      await first.close();
      final reopened = LocalStore(
        database: HistoryDatabase(NativeDatabase(file)),
      );
      final restored = await reopened.readSessions();
      expect(restored.activeId, b.id);
      expect(
        restored.sessions.map((session) => session.messages.single.content),
        ['One checkpoint', 'Two checkpoint'],
      );
      await reopened.close();
    },
  );
}

class _SelectCount extends QueryInterceptor {
  int total = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) {
    if (statement.startsWith('SELECT')) total++;
    return super.runSelect(executor, statement, args);
  }
}
