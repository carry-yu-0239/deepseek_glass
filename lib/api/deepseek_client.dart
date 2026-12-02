import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/chat_message.dart';

/// DeepSeek official Anthropic-compatible Messages API used by chat-demo.
/// Docs: https://api-docs.deepseek.com/zh-cn/api/create-message
class DeepSeekClient {
  DeepSeekClient({http.Client? client}) : _client = client ?? http.Client();
  final http.Client _client;
  static const _base = 'https://api.deepseek.com/anthropic/v1';

  Future<void> verifyKey(String key) async {
    final response = await _client.get(
      Uri.parse('https://api.deepseek.com/models'),
      headers: {'Authorization': 'Bearer $key'},
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(_error(response));
    }
  }

  Stream<String> streamReply({
    required String apiKey,
    required List<ChatMessage> history,
    required bool thinking,
    required bool webSearch,
  }) async* {
    final messages = history.map((m) => {
      'role': m.role,
      'content': m.content,
    }).toList();
    final payload = <String, dynamic>{
      'model': 'deepseek-flash',
      'max_tokens': 8192,
      'system': '你是一个严谨、清晰、善于解释问题的 AI 助手。使用用户当前使用的语言回答。',
      'messages': messages,
      'thinking': {'type': thinking ? 'enabled' : 'disabled'},
      'tools': webSearch ? [
        {'type': 'deepseek_web_search', 'name': 'deepseek_web_search'},
        {'type': 'deepseek_read_url', 'name': 'deepseek_read_url'},
      ] : [],
      'safety_check': {'level': 'high'},
      'title': {'enabled': false},
    };
    final request = http.Request('POST', Uri.parse('$_base/messages'))
      ..headers.addAll({
        'x-api-key': apiKey,
        'Content-Type': 'application/json',
        'Accept': 'text/event-stream',
      })
      ..body = jsonEncode(payload);
    final response = await _client.send(request);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final body = await response.stream.bytesToString();
      throw Exception(_decodeError(body, response.statusCode));
    }
    final contentType = response.headers['content-type'] ?? '';
    if (!contentType.contains('text/event-stream')) {
      throw Exception('服务端没有返回 SSE 流，请检查 API 地址或服务状态。');
    }
    var buffer = '';
    await for (final chunk in response.stream.transform(utf8.decoder)) {
      buffer += chunk;
      while (true) {
        final boundary = buffer.indexOf('\n\n');
        if (boundary < 0) break;
        final frame = buffer.substring(0, boundary).trim();
        buffer = buffer.substring(boundary + 2);
        String? eventName;
        final data = <String>[];
        for (final line in frame.split('\n')) {
          if (line.startsWith('event:')) eventName = line.substring(6).trim();
          if (line.startsWith('data:')) data.add(line.substring(5).trim());
        }
        if (data.isEmpty) continue;
        final raw = data.join('\n');
        dynamic event;
        try { event = jsonDecode(raw); } catch (_) { continue; }
        if (event is! Map<String, dynamic>) continue;
        if (event['type'] == 'error' || event.containsKey('error')) {
          throw Exception(event['error']?['message'] ?? raw);
        }
        if (event['type'] == 'content_block_delta') {
          final delta = event['delta'];
          if (delta is Map && delta['type'] == 'text_delta') {
            yield delta['text']?.toString() ?? '';
          } else if (delta is Map && delta['type'] == 'thinking_delta') {
            // Thinking is intentionally not mixed into the visible answer.
          }
        }
        if (eventName == 'error') throw Exception(raw);
        if (event['type'] == 'message_stop') return;
      }
    }
  }

  String _error(http.Response response) => _decodeError(response.body, response.statusCode);
  String _decodeError(String body, int status) {
    try {
      final decoded = jsonDecode(body);
      return decoded['error']?['message']?.toString() ?? 'HTTP $status: $body';
    } catch (_) { return 'HTTP $status: $body'; }
  }
  void close() => _client.close();
}
