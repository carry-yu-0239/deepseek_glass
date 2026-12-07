import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/models/usage.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
// The transitive test hook lets us fail the real preferences commit path.
// ignore: depend_on_referenced_packages
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

const _v1 = 'glassseek_history_v1';
const _v2 = 'glassseek_sessions_v2';
const _key = 'glassseek_history_aes_key_v2';
const _marker = 'glassseek_sessions_v3_manifest';
const _recordPrefix = 'glassseek_sessions_v3_record_';

Map<String, String> _slots(SharedPreferences prefs) => {
  for (final key in prefs.getKeys())
    if (key.startsWith(_recordPrefix)) key: prefs.getString(key)!,
};

class _CountingSession extends ChatSession {
  _CountingSession(String id, String message)
    : super(
        id: id,
        messages: [ChatMessage(role: 'user', content: message)],
      );

  int exports = 0;

  @override
  Map<String, dynamic> toJson() {
    exports++;
    return super.toJson();
  }
}

class _FailingPrefs extends InMemorySharedPreferencesStore {
  _FailingPrefs({Map<String, Object> initial = const {}})
    : super.withData({
        for (final e in initial.entries) 'flutter.${e.key}': e.value,
      });

  bool failMarker = false;

  @override
  Future<bool> setValue(String type, String key, Object value) {
    if (failMarker && key == 'flutter.$_marker') {
      failMarker = false;
      return Future.value(false);
    }
    return super.setValue(type, key, value);
  }
}

Future<({String content, String key})> _v2Fixture() async {
  final cipher = AesGcm.with256bits();
  final secret = await cipher.newSecretKey();
  final started = DateTime.utc(2026, 11, 1);
  final ledger = DeepSeekUsage([
    DeepSeekUsageRecord(
      id: 'old-request',
      model: 'deepseek-v4-pro',
      startedAt: started,
      reportedAt: started.add(const Duration(seconds: 10)),
      output: 91,
      complete: true,
    ),
  ]);
  final payload = jsonEncode({
    'activeId': 'old-private-session',
    'sessions': [
      ChatSession(
        id: 'old-private-session',
        name: '旧会话',
        favorite: true,
        messages: [ChatMessage(role: 'user', content: 'v2 private message')],
      ).toJson(),
    ],
    'usage': ledger.toJson(),
  });
  final box = await cipher.encrypt(utf8.encode(payload), secretKey: secret);
  return (
    content: base64Encode(box.concatenation()),
    key: base64Encode(await secret.extractBytes()),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'generation settings persist with the API key stored separately',
    () async {
      const settings = GenerationSettings(
        model: 'deepseek-v4-pro',
        maxTokens: 24576,
        effort: 'max',
        thinking: false,
        readLinks: false,
        sampling: SamplingMode.topP,
        topP: .84,
        system: '回答使用中文',
      );
      final store = LocalStore();
      await store.saveApiKey(' key-private-123 ');
      await store.saveGenerationSettings(settings);
      final restarted = LocalStore();
      expect(
        (await restarted.readGenerationSettings()).toJson(),
        settings.toJson(),
      );
      expect(await restarted.readApiKey(), 'key-private-123');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys().join(), isNot(contains('deepseek_api_key')));
      expect(
        prefs.getKeys().map(prefs.get).join(),
        isNot(contains('key-private-123')),
      );
      await restarted.clearApiKey();
      expect(await store.readApiKey(), isNull);
    },
  );

  test(
    'legacy plaintext migrates only after encrypted marker commits',
    () async {
      final legacy = jsonEncode([
        {'role': 'user', 'content': 'v1 private message'},
      ]);
      final backend = _FailingPrefs(initial: {_v1: legacy})..failMarker = true;
      SharedPreferencesStorePlatform.instance = backend;

      await expectLater(LocalStore().readSessions(), throwsStateError);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(_v1), legacy);
      expect(prefs.getString(_marker), isNull);

      final saved = await LocalStore().readSessions();
      expect(
        saved.sessions.single.messages.single.content,
        'v1 private message',
      );
      expect(prefs.getString(_v1), isNull);
      expect(prefs.getString(_marker), isNotNull);
      expect(_slots(prefs), hasLength(1));
      expect(_slots(prefs).values.single, isNot(contains('private message')));
      final restored = await LocalStore().readSessions();
      expect(
        restored.sessions.single.messages.single.content,
        'v1 private message',
      );
      expect(restored.activeId, saved.activeId);
    },
  );

  test('v2 migration preserves the secure key, active ID, and usage', () async {
    final legacy = await _v2Fixture();
    SharedPreferences.setMockInitialValues({_v2: legacy.content});
    FlutterSecureStorage.setMockInitialValues({_key: legacy.key});
    final store = LocalStore();
    final history = await store.readSessions();
    expect(history.activeId, 'old-private-session');
    expect(history.sessions.single.name, '旧会话');
    expect(history.sessions.single.favorite, true);
    expect(
      history.sessions.single.messages.single.content,
      'v2 private message',
    );
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_v2), isNull);
    expect(prefs.getString(_marker), isNot(contains('old-private-session')));
    expect(_slots(prefs), hasLength(2));
    expect(await const FlutterSecureStorage().read(key: _key), legacy.key);
    final restored = LocalStore();
    await restored.readSessions();
    expect(restored.usageLedger.output, 91);
    expect(restored.usageLedger.records.single.id, 'old-request');
  });

  test('encrypted history with a missing key is not replaced', () async {
    final legacy = await _v2Fixture();
    SharedPreferences.setMockInitialValues({_v2: legacy.content});
    final store = LocalStore();
    await expectLater(store.readSessions(), throwsStateError);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_v2), legacy.content);
    expect(prefs.getString(_marker), isNull);
    expect(await const FlutterSecureStorage().read(key: _key), isNull);
  });

  test(
    'dirty saves never serialize or reencrypt a clean conversation',
    () async {
      final one = _CountingSession('one', 'first');
      final two = _CountingSession('two', 'second');
      final store = LocalStore();
      await store.saveSessions([one, two], 'one');
      final prefs = await SharedPreferences.getInstance();
      final before = _slots(prefs);
      expect(before, hasLength(2));
      expect(one.exports, 1);
      expect(two.exports, 1);

      one.messages.single.content = 'first edited';
      store.dirtySessionIds = {'one'};
      await store.saveSessions([one, two], 'two');
      expect(one.exports, 2);
      expect(two.exports, 1);
      expect(
        _slots(prefs).keys.toSet().intersection(before.keys.toSet()),
        hasLength(1),
      );
      expect(_slots(prefs), hasLength(2));

      final saved = await LocalStore().readSessions();
      expect(saved.activeId, 'two');
      expect(saved.sessions.map((s) => s.messages.single.content), [
        'first edited',
        'second',
      ]);
    },
  );

  test(
    'damaged history slot is isolated without touching encrypted data',
    () async {
      final store = LocalStore();
      await store.saveSessions([
        _CountingSession('one', 'first'),
        _CountingSession('two', 'second'),
      ], 'one');
      final prefs = await SharedPreferences.getInstance();
      final slots = _slots(prefs);
      await prefs.setString(slots.keys.first, slots.values.last);
      final damaged = _slots(prefs);
      final manifest = prefs.getString(_marker);
      final key = await const FlutterSecureStorage().read(key: _key);

      final recovered = LocalStore();
      final healthy = await recovered.readSessions();
      expect(healthy.sessions.map((s) => s.id), ['two']);
      expect(healthy.activeId, 'two');
      await expectLater(
        recovered.saveSessions(healthy.sessions, 'two'),
        throwsStateError,
      );
      // A new writer that has not read history must also refuse to replace it.
      await expectLater(
        LocalStore().saveSessions(healthy.sessions, 'two'),
        throwsStateError,
      );
      expect(_slots(prefs), damaged);
      expect(prefs.getString(_marker), manifest);
      expect(await const FlutterSecureStorage().read(key: _key), key);
    },
  );

  test('damaged draft view does not hide its healthy conversation', () async {
    final store = LocalStore()..draftTexts = {'one': 'unfinished'};
    await store.saveSessions([_CountingSession('one', 'hello')], 'one');
    final prefs = await SharedPreferences.getInstance();
    final slots = _slots(prefs);
    final view = slots.keys.last;
    final manifest = prefs.getString(_marker);
    await prefs.setString(view, 'invalid draft slot');
    final recovery = LocalStore();
    final saved = await recovery.readSessions();
    expect(saved.sessions.single.messages.single.content, 'hello');
    expect(recovery.draftTexts, isEmpty);
    expect(recovery.recoveryIssues.single.kind, LocalRecordKind.view);
    expect(recovery.recoveryIssues.single.sessionId, 'one');
    await expectLater(
      recovery.saveSessions(saved.sessions, 'one'),
      throwsStateError,
    );
    expect(prefs.getString(_marker), manifest);
    expect(prefs.getString(view), 'invalid draft slot');
    await prefs.setString(view, slots[view]!);
    await recovery.retryRecovery();
    expect(recovery.recoveryIssues, isEmpty);
    expect(recovery.draftTexts, {'one': 'unfinished'});
  });

  test(
    'drafts and offsets are independent encrypted records and prune on delete',
    () async {
      final one = _CountingSession('one', 'first');
      final two = _CountingSession('two', 'second');
      final store = LocalStore();
      await store.saveSessions([one, two], 'one');
      final prefs = await SharedPreferences.getInstance();
      final before = _slots(prefs);

      store
        ..dirtySessionIds = {}
        ..draftTexts = {'one': 'private draft', 'two': 'unsent another'}
        ..readingOffsets = {'one': 134.25, 'two': 78.0, 'invalid': 50.0};
      await store.saveSessions([one, two], 'one');
      expect(one.exports, 1);
      expect(two.exports, 1);
      final after = _slots(prefs);
      expect(after, hasLength(4));
      for (final entry in before.entries) {
        expect(after[entry.key], entry.value);
      }
      expect(after.values.join(), isNot(contains('private draft')));
      final restarted = LocalStore();
      await restarted.readSessions();
      expect(restarted.draftTexts, {
        'one': 'private draft',
        'two': 'unsent another',
      });
      expect(restarted.readingOffsets, {'one': 134.25, 'two': 78.0});

      restarted
        ..dirtySessionIds = {}
        ..draftTexts = {'two': ''};
      await restarted.saveSessions([two], 'two');
      final finalRestart = LocalStore();
      final saved = await finalRestart.readSessions();
      expect(saved.sessions.map((s) => s.id), ['two']);
      expect(finalRestart.draftTexts, isEmpty);
      expect(finalRestart.readingOffsets, {'two': 78.0});
      expect(_slots(prefs), hasLength(2));
    },
  );

  test('attachment-only and quote drafts survive reopen by session', () async {
    final one = _CountingSession('one', 'first');
    final two = _CountingSession('two', 'second');
    final store = LocalStore()..draftTexts = {'two': 'legacy draft'};
    await store.saveSessions([one, two], 'one');
    final migrated = LocalStore();
    await migrated.readSessions();
    expect(migrated.draftSnapshots['two']?.text, 'legacy draft');

    final old = DraftSnapshot(
      attachments: const [
        DraftAttachment(assetId: 'first', name: 'same.pdf', size: 8),
        DraftAttachment(assetId: 'second', name: 'same.pdf', size: 8),
      ],
    );
    final other = DraftSnapshot(
      references: const ['workspace-ref'],
      quote: DraftClassroomQuote(
        snippetId: 'C13',
        text: '引用原文',
        at: DateTime.utc(2026, 12, 7),
      ),
      updatedAt: DateTime.utc(2026, 12, 7),
    );
    migrated.draftSnapshots = {'one': old, 'two': other};
    await migrated.saveSessions([one, two], 'two');
    final restart = LocalStore();
    await restart.readSessions();
    expect(restart.draftSnapshots['one']?.toJson(), old.toJson());
    expect(restart.draftSnapshots['two']?.toJson(), other.toJson());
    final prefs = await SharedPreferences.getInstance();
    expect(_slots(prefs).values.join(), isNot(contains('same.pdf')));
  });

  test(
    'failed draft manifest preserves the previously committed asset IDs',
    () async {
      final backend = _FailingPrefs();
      SharedPreferencesStorePlatform.instance = backend;
      final session = _CountingSession('one', 'history');
      final attachments = [
        const DraftAttachment(assetId: 'original', name: 'draft.pdf', size: 8),
      ];
      final original = DraftSnapshot(attachments: attachments);
      attachments.clear();
      final store = LocalStore()..draftSnapshots = {'one': original};
      await store.saveSessions([session], 'one');

      final replacement = DraftSnapshot(
        attachments: const [
          DraftAttachment(assetId: 'replacement', name: 'draft.pdf', size: 8),
        ],
      );
      backend.failMarker = true;
      store
        ..dirtySessionIds = {}
        ..draftSnapshots = {'one': replacement};
      await expectLater(store.saveSessions([session], 'one'), throwsStateError);

      final previous = LocalStore();
      await previous.readSessions();
      expect(
        previous.draftSnapshots['one']?.attachments.single.assetId,
        'original',
      );

      store.dirtySessionIds = {};
      await store.saveSessions([session], 'one');
      final recovered = LocalStore();
      await recovered.readSessions();
      expect(
        recovered.draftSnapshots['one']?.attachments.single.assetId,
        'replacement',
      );

      recovered.draftSnapshots = {};
      await recovered.saveSessions([session], 'one');
      final cleared = LocalStore();
      await cleared.readSessions();
      expect(cleared.draftSnapshots, isEmpty);
    },
  );

  test(
    'queued mutations snapshot only the affected IDs and merge independent state',
    () async {
      final one = _CountingSession('one', 'start');
      final two = _CountingSession('two', 'other');
      final store = LocalStore();
      await store.saveSessions([one, two], 'one');

      one.messages.single.content = 'saved one';
      store
        ..dirtySessionIds = {'one'}
        ..draftTexts = {'one': 'saved draft'};
      final saveOne = store.saveSessions([one, two], 'one');
      one.messages.single.content = 'unsaved one';
      two.messages.single.content = 'saved two';
      store
        ..dirtySessionIds = {'two'}
        ..readingOffsets = {'two': 100};
      final saveTwo = store.saveSessions([one, two], 'two');
      two.messages.single.content = 'unsaved two';
      await Future.wait([saveOne, saveTwo]);

      final restart = LocalStore();
      final saved = await restart.readSessions();
      expect(saved.sessions.map((s) => s.messages.single.content), [
        'saved one',
        'saved two',
      ]);
      expect(saved.activeId, 'two');
      expect(restart.draftTexts, {'one': 'saved draft'});
      expect(restart.readingOffsets, {'two': 100.0});
      expect(one.exports, 2);
      expect(two.exports, 2);
    },
  );

  test(
    'failed commit leaves old history; next write retries staged updates',
    () async {
      final one = _CountingSession('one', 'start');
      final backend = _FailingPrefs();
      SharedPreferencesStorePlatform.instance = backend;
      final store = LocalStore();
      await store.saveSessions([one], 'one');
      final prefs = await SharedPreferences.getInstance();
      final marker = prefs.getString(_marker);

      backend.failMarker = true;
      one.messages.single.content = 'staged';
      store
        ..dirtySessionIds = {'one'}
        ..draftTexts = {'one': 'staged draft'};
      await expectLater(store.saveSessions([one], 'one'), throwsStateError);
      expect(prefs.getString(_marker), marker);
      final previous = await LocalStore().readSessions();
      expect(previous.sessions.single.messages.single.content, 'start');
      expect(_slots(prefs), hasLength(1));

      store
        ..dirtySessionIds = {}
        ..readingOffsets = {'one': 50};
      await store.saveSessions([one], 'one');
      final recovered = LocalStore();
      final saved = await recovered.readSessions();
      expect(saved.sessions.single.messages.single.content, 'staged');
      expect(recovered.draftTexts, {'one': 'staged draft'});
      expect(recovered.readingOffsets, {'one': 50.0});
      expect(_slots(prefs), hasLength(2));
      expect(one.exports, 2);
    },
  );
  test(
    'failed explicit history mutation never reappears in a later checkpoint',
    () async {
      final backend = _FailingPrefs();
      SharedPreferencesStorePlatform.instance = backend;
      final store = LocalStore();
      final one = _CountingSession('one', 'first');
      final two = _CountingSession('two', 'second');
      await store.saveSessions([one, two], 'one');
      backend.failMarker = true;
      store
        ..dirtySessionIds = {}
        ..draftTexts = {'two': 'retryable draft'};
      await expectLater(
        store.saveSessions([one, two], 'one'),
        throwsStateError,
      );

      final staged = ChatSession(
        id: 'one',
        archived: true,
        messages: one.messages,
      );
      backend.failMarker = true;
      store
        ..dirtySessionIds = {'one'}
        ..keepFailedSave = false;
      await expectLater(
        store.saveSessions([staged, two], 'two'),
        throwsStateError,
      );
      final afterFailure = await LocalStore().readSessions();
      expect(afterFailure.activeId, 'one');
      expect(afterFailure.sessions.first.archived, isFalse);

      store.dirtySessionIds = {};
      await store.saveSessions([one, two], 'one');
      final reopened = LocalStore();
      final afterCheckpoint = await reopened.readSessions();
      expect(afterCheckpoint.activeId, 'one');
      expect(afterCheckpoint.sessions.first.archived, isFalse);
      expect(reopened.draftTexts, {'two': 'retryable draft'});
    },
  );
}
