import 'dart:convert';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('legacy messages are migrated, encrypted and restored', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      'glassseek_history_v1': jsonEncode([{'role': 'user', 'content': 'private-message'}]),
    });
    final store = LocalStore();
    final saved = await store.readSessions();
    expect(saved.sessions.single.messages.single.content, 'private-message');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.containsKey('glassseek_history_v1'), false);
    expect(prefs.getString('glassseek_sessions_v2'), isNot(contains('private-message')));
    final restored = await store.readSessions();
    expect(restored.sessions.single.messages.single.content, 'private-message');
    expect(restored.activeId, saved.activeId);
  });
}
