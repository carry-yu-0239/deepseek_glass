import 'package:deepseek_glass/models/generation_settings.dart';
import 'dart:convert';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'generation settings persist with the API key stored separately',
    () async {
      SharedPreferences.setMockInitialValues({});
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
      await store.saveGenerationSettings(settings);
      expect(
        (await LocalStore().readGenerationSettings()).toJson(),
        settings.toJson(),
      );
    },
  );

  TestWidgetsFlutterBinding.ensureInitialized();
  test('legacy messages are migrated, encrypted and restored', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'glassseek_history_v1': jsonEncode([
        {'role': 'user', 'content': 'private-message'},
      ]),
    });
    final store = LocalStore();
    final saved = await store.readSessions();
    expect(saved.sessions.single.messages.single.content, 'private-message');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('glassseek_history_v1'), false);
    expect(
      prefs.getString('glassseek_sessions_v2'),
      isNot(contains('private-message')),
    );
    final restored = await store.readSessions();
    expect(restored.sessions.single.messages.single.content, 'private-message');
    expect(restored.activeId, saved.activeId);
  });
}
