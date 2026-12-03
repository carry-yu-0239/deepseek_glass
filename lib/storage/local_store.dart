import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/chat_message.dart';
import '../models/generation_settings.dart';
import '../models/usage.dart';

class LocalStore {
  static const _secure = FlutterSecureStorage();
  static const _keyName = 'deepseek_api_key';
  static const _historyName = 'glassseek_history_v1';
  static const _encryptedName = 'glassseek_sessions_v2';
  static const _encryptionKeyName = 'glassseek_history_aes_key_v2';
  final _cipher = AesGcm.with256bits();
  Future<void> _writeTail = Future.value();
  DeepSeekUsage usageLedger = DeepSeekUsage();

  static const _settingsName = 'glassseek_generation_settings_v1';

  Future<GenerationSettings> readGenerationSettings() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_settingsName);
    if (raw == null) return const GenerationSettings();
    try {
      return GenerationSettings.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
    } on Object {
      return const GenerationSettings();
    }
  }

  Future<void> saveGenerationSettings(GenerationSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(_settingsName, jsonEncode(settings.toJson()))) {
      throw StateError('无法保存设置');
    }
  }

  Future<String?> readApiKey() => _secure.read(key: _keyName);
  Future<void> saveApiKey(String value) =>
      _secure.write(key: _keyName, value: value.trim());
  Future<void> clearApiKey() => _secure.delete(key: _keyName);

  Future<SecretKey> _historyKey({required bool create}) async {
    final existing = await _secure.read(key: _encryptionKeyName);
    if (existing != null) return SecretKey(base64Decode(existing));
    if (!create) throw StateError('本地会话加密密钥丢失。');
    final key = await _cipher.newSecretKey();
    await _secure.write(
      key: _encryptionKeyName,
      value: base64Encode(await key.extractBytes()),
    );
    return key;
  }

  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async {
    final prefs = await SharedPreferences.getInstance();
    final encrypted = prefs.getString(_encryptedName);
    if (encrypted != null) {
      final key = await _historyKey(create: false);
      final box = SecretBox.fromConcatenation(
        base64Decode(encrypted),
        nonceLength: 12,
        macLength: 16,
      );
      final json =
          jsonDecode(utf8.decode(await _cipher.decrypt(box, secretKey: key)))
              as Map;
      final ledger = json['usage'];
      if (ledger is Map) usageLedger = DeepSeekUsage.fromJson(ledger);
      final sessions = (json['sessions'] as List)
          .map((e) => ChatSession.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
      return (sessions: sessions, activeId: json['activeId'] as String?);
    }
    final legacy = prefs.getString(_historyName);
    if (legacy == null) return (sessions: <ChatSession>[], activeId: null);
    final messages = (jsonDecode(legacy) as List)
        .map((e) => ChatMessage.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
    final session = ChatSession(messages: messages);
    await saveSessions([session], session.id);
    // Delete the plaintext only after the encrypted migration has succeeded.
    await prefs.remove(_historyName);
    return (sessions: [session], activeId: session.id);
  }

  Future<void> saveSessions(List<ChatSession> sessions, String activeId) {
    final snapshot = jsonEncode({
      'activeId': activeId,
      'sessions': sessions.map((s) => s.toJson()).toList(),
      if (usageLedger.requests > 0) 'usage': usageLedger.toJson(),
    });
    final write = _writeTail.then((_) async {
      final prefs = await SharedPreferences.getInstance();
      final key = await _historyKey(create: !prefs.containsKey(_encryptedName));
      final box = await _cipher.encrypt(utf8.encode(snapshot), secretKey: key);
      final ok = await prefs.setString(
        _encryptedName,
        base64Encode(box.concatenation()),
      );
      if (!ok) throw StateError('无法保存本地会话。');
    });
    _writeTail = write.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return write;
  }
}
