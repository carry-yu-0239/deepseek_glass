import 'dart:convert';
import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

String frame(Map<String, dynamic> event) => 'data: ' + jsonEncode(event) + '\r\n\r\n';

void main() {
  final history = [ChatMessage(role: 'user', content: '你好')];

  test('requests SSE and reconstructs text, thinking and citation blocks', () async {
    final client = DeepSeekClient(client: MockClient((request) async {
      final body = jsonDecode(request.body) as Map;
      expect(body['stream'], true);
      expect(body['tools'], isNotEmpty);
      expect(request.headers['x-api-key'], 'test');
      final events = <Map<String, dynamic>>[
        {'type': 'content_block_start', 'index': 0, 'content_block': {'type': 'thinking', 'thinking': ''}},
        {'type': 'content_block_delta', 'index': 0, 'delta': {'type': 'thinking_delta', 'thinking': 'analysis'}},
        {'type': 'content_block_delta', 'index': 0, 'delta': {'type': 'signature_delta', 'signature': 'sig'}},
        {'type': 'content_block_stop', 'index': 0},
        {'type': 'content_block_start', 'index': 1, 'content_block': {'type': 'text', 'text': ''}},
        {'type': 'content_block_delta', 'index': 1, 'delta': {'type': 'text_delta', 'text': '你好'}},
        {'type': 'content_block_delta', 'index': 1, 'delta': {'type': 'citations_delta', 'citation': {'url': 'https://example.com'}}},
        {'type': 'content_block_stop', 'index': 1},
        {'type': 'message_delta', 'delta': {'stop_reason': 'end_turn'}},
        {'type': 'message_stop'},
      ];
      return http.Response.bytes(utf8.encode(': keep-alive\r\n\r\n' + events.map(frame).join()), 200,
        headers: {'content-type': 'text/event-stream; charset=utf-8'});
    }));
    addTearDown(client.close);
    List<Map<String, dynamic>>? blocks;
    final result = await client.streamReply(apiKey: 'test', history: history,
      thinking: true, webSearch: true, onComplete: (value) => blocks = value).join();
    expect(result, '你好');
    expect(blocks![0]['signature'], 'sig');
    expect(blocks![1]['citations'], isNotEmpty);
  });

  test('EOF before message_stop is an error', () async {
    final client = DeepSeekClient(client: MockClient((_) async => http.Response(
      frame({'type': 'content_block_start', 'index': 0, 'content_block': {'type': 'text', 'text': 'partial'}}),
      200, headers: {'content-type': 'text/event-stream'})));
    addTearDown(client.close);
    await expectLater(client.streamReply(apiKey: 'test', history: history,
      thinking: false, webSearch: false).join(), throwsFormatException);
  });

  test('unnamed server error is reported', () async {
    final client = DeepSeekClient(client: MockClient((_) async => http.Response(
      frame({'error': {'message': 'generation timeout'}}),
      200, headers: {'content-type': 'text/event-stream'})));
    addTearDown(client.close);
    await expectLater(client.streamReply(apiKey: 'test', history: history,
      thinking: false, webSearch: false).join(), throwsException);
  });

  test('restored pending messages are interrupted', () {
    final restored = ChatMessage.fromJson({'role': 'assistant', 'content': '', 'status': 'pending'});
    expect(restored.status, MessageStatus.interrupted);
  });
}
