import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/chat_message.dart';

class LocalStore {
  static const _secure = FlutterSecureStorage();
  static const _keyName = 'deepseek_api_key';
  static const _historyName = 'glassseek_history_v1';

  Future<String?> readApiKey() => _secure.read(key: _keyName);
  Future<void> saveApiKey(String value) => _secure.write(key: _keyName, value: value.trim());
  Future<void> clearApiKey() => _secure.delete(key: _keyName);

  Future<List<ChatMessage>> readMessages() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_historyName);
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List)
          .map((e) => ChatMessage.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) { return []; }
  }

  Future<void> saveMessages(List<ChatMessage> messages) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_historyName, jsonEncode(messages.map((e) => e.toJson()).toList()));
  }
}
