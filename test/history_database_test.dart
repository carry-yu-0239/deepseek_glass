import 'dart:convert';
import 'dart:io';

import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/screens/history_sheet.dart';
import 'package:deepseek_glass/storage/history_database.dart';
import 'package:deepseek_glass/storage/local_store.dart';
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
      final previous = ReplyVersion.freeze(
        ChatMessage(
          id: 'first-reply',
          role: 'assistant',
          versionId: 'first-version',
          content: '私密历史回复检索-marker',
        ),
      );
      final sessions = List.generate(
        140,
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
      final db = HistoryDatabase(NativeDatabase(file));
      final store = LocalStore(database: db);
      final loaded = await store.readSessions();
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
      expect(matches.matches(HistoryFilter.chats, '历史回复检索').length, 140);
      expect(
        matches.matches(HistoryFilter.chats, 'Private-file-marker').length,
        140,
      );
      for (final (table, count) in [
        ('sessions', 140),
        ('messages', 280),
        ('reply_versions', 140),
        ('attachment_metadata', 140),
      ]) {
        final row = await db
            .customSelect('SELECT count(*) AS total FROM $table')
            .getSingle();
        expect(row.read<int>('total'), count);
      }

      // Inspect both main and WAL bytes while the connection is live.
      for (final entity in directory.listSync().whereType<File>()) {
        final content = latin1.decode(await entity.readAsBytes());
        for (final marker in [
          'Private-title-marker',
          'Private-body-marker',
          'Private-file-marker',
          'Private-draft-marker',
          'private-conversation-',
          latin1.decode(utf8.encode('私密历史回复检索-marker')),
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
