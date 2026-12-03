import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:deepseek_glass/models/chat_message.dart';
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

  test('authenticated slot names reject replaced ciphertext', () async {
    final store = LocalStore();
    await store.saveSessions([
      _CountingSession('one', 'first'),
      _CountingSession('two', 'second'),
    ], 'two');
    final prefs = await SharedPreferences.getInstance();
    final slots = _slots(prefs);
    await prefs.setString(slots.keys.first, slots.values.last);

    await expectLater(
      LocalStore().readSessions(),
      throwsA(isA<SecretBoxAuthenticationError>()),
    );
    expect(prefs.getString(_marker), isNotNull);
    expect(await const FlutterSecureStorage().read(key: _key), isNotNull);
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
}
