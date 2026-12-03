import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/chat_message.dart';

class DeepSeekClient {
  DeepSeekClient({http.Client? client}) : _client = client ?? http.Client();
  final http.Client _client;
  static const _base = 'https://api.deepseek.com/anthropic/v1';
  static const connectionTimeout = Duration(seconds: 30);
  static const idleTimeout = Duration(seconds: 90);
  static const totalTimeout = Duration(minutes: 10);

  Future<void> verifyKey(String key) async {
    final response = await _client.get(
      Uri.parse('https://api.deepseek.com/models'),
      headers: {'Authorization': 'Bearer $key'},
    ).timeout(connectionTimeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw Exception(_decodeError(response.body, response.statusCode));
    }
  }

  Stream<String> streamReply({
    required String apiKey,
    required List<ChatMessage> history,
    required bool thinking,
    required bool webSearch,
    Future<void>? abortTrigger,
    void Function(List<Map<String, dynamic>> blocks)? onComplete,
  }) async* {
    final messages = history
        .where((m) => m.status == MessageStatus.completed && m.content.trim().isNotEmpty)
        .map((m) => m.toApiJson()).toList();
    final payload = <String, dynamic>{
      'model': 'deepseek-flash',
      'stream': true,
      'max_tokens': 8192,
      'system': '你是一个严谨、清晰、善于解释问题的 AI 助手。使用用户当前使用的语言回答。',
      'messages': messages,
      'thinking': {'type': thinking ? 'enabled' : 'disabled'},
      if (webSearch) 'tools': [
        {'type': 'deepseek_web_search', 'name': 'deepseek_web_search'},
        {'type': 'deepseek_read_url', 'name': 'deepseek_read_url'},
      ],
      'safety_check': {'level': 'high'},
      'title': {'enabled': false},
    };
    final deadline = Completer<void>();
    final timer = Timer(totalTimeout, () => deadline.complete());
    final request = http.AbortableRequest(
      'POST', Uri.parse('$_base/messages'),
      abortTrigger: abortTrigger == null
          ? deadline.future
          : Future.any<void>([abortTrigger, deadline.future]),
    )..headers.addAll({
      'x-api-key': apiKey,
      'Content-Type': 'application/json',
      'Accept': 'text/event-stream',
    })..body = jsonEncode(payload);

    final blocks = <int, Map<String, dynamic>>{};
    final data = <String>[];
    String? eventName;
    String? stopReason;
    try {
      final response = await _client.send(request).timeout(connectionTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final body = await response.stream.bytesToString().timeout(connectionTimeout);
        throw Exception(_decodeError(body, response.statusCode));
      }
      if (!(response.headers['content-type'] ?? '').toLowerCase().contains('text/event-stream')) {
        throw const FormatException('服务端没有返回 SSE 流。');
      }
      final lines = response.stream.timeout(idleTimeout)
          .transform(utf8.decoder).transform(const LineSplitter());
      await for (final line in lines) {
        if (line.isNotEmpty) {
          if (line.startsWith('event:')) eventName = line.substring(6).trim();
          if (line.startsWith('data:')) {
            final value = line.substring(5);
            data.add(value.startsWith(' ') ? value.substring(1) : value);
          }
          continue;
        }
        if (data.isEmpty) {
          eventName = null;
          continue;
        }
        final raw = data.join('\n');
        data.clear();
        final event = jsonDecode(raw);
        final type = eventName;
        eventName = null;
        if (event is! Map<String, dynamic>) {
          throw const FormatException('无效的 SSE 事件。');
        }
        if (type == 'error' || event['type'] == 'error' || event.containsKey('error')) {
          final error = event['error'];
          throw Exception(error is Map ? error['message'] ?? '服务端异常' : '服务端异常');
        }
        final index = event['index'];
        switch (event['type']) {
          case 'content_block_start':
            final value = event['content_block'];
            if (index is! int || value is! Map) {
              throw const FormatException('无效的内容块。');
            }
            final block = Map<String, dynamic>.from(value);
            blocks[index] = block;
            final text = block['text'] as String? ?? '';
            if (block['type'] == 'text' && text.isNotEmpty) yield text;
            break;
          case 'content_block_delta':
            final delta = event['delta'];
            final block = blocks[index];
            if (block == null || delta is! Map) {
              throw const FormatException('内容块增量缺少对应的起始事件。');
            }
            switch (delta['type']) {
              case 'text_delta':
                final text = delta['text']?.toString() ?? '';
                block['text'] = (block['text']?.toString() ?? '') + text;
                if (text.isNotEmpty) yield text;
                break;
              case 'thinking_delta':
                block['thinking'] = (block['thinking']?.toString() ?? '') + (delta['thinking']?.toString() ?? '');
                break;
              case 'signature_delta':
                block['signature'] = (block['signature']?.toString() ?? '') + (delta['signature']?.toString() ?? '');
                break;
              case 'citations_delta':
                final citation = delta['citation'];
                if (citation is Map) {
                  block['citations'] = [
                    ...?(block['citations'] as List?),
                    Map<String, dynamic>.from(citation),
                  ];
                }
                break;
              case 'input_json_delta':
                block['_partial_json'] = (block['_partial_json']?.toString() ?? '') + (delta['partial_json']?.toString() ?? '');
                break;
            }
            break;
          case 'content_block_stop':
            final block = blocks[index];
            final partial = block?.remove('_partial_json');
            if (block != null && partial is String) block['input'] = jsonDecode(partial);
            break;
          case 'message_delta':
            final delta = event['delta'];
            if (delta is Map) stopReason = delta['stop_reason'] as String? ?? stopReason;
            break;
          case 'message_stop':
            if (stopReason == 'max_tokens') throw const FormatException('回复达到长度限制，已中断。');
            if (stopReason == 'refusal') throw const FormatException('服务端拒绝了本次请求。');
            final indices = blocks.keys.toList()..sort();
            onComplete?.call(indices.map((i) => blocks[i]!).toList());
            return;
        }
      }
      throw const FormatException('连接在回复完成前断开，请重试。');
    } on TimeoutException {
      throw Exception('网络连接或响应超时，请重试。');
    } finally {
      timer.cancel();
      if (!deadline.isCompleted) deadline.complete();
    }
  }

  String _decodeError(String body, int status) {
    try {
      final decoded = jsonDecode(body);
      final message = decoded['error']?['message'];
      if (message is String) return 'HTTP $status: $message';
    } catch (_) {}
    return 'HTTP $status: 请求失败';
  }

  void close() => _client.close();
}
