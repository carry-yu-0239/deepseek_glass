import 'dart:convert';
import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/models/reply_failure.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

String frame(Map<String, dynamic> event) =>
    'data: ' + jsonEncode(event) + '\r\n\r\n';

void main() {
  final history = [ChatMessage(role: 'user', content: '你好')];

  test(
    'requests SSE and reconstructs text, thinking and citation blocks',
    () async {
      final client = DeepSeekClient(
        client: MockClient((request) async {
          final body = jsonDecode(request.body) as Map;
          expect(body['stream'], true);
          expect(body['tools'], isNotEmpty);
          expect(request.headers['x-api-key'], 'test');
          final events = <Map<String, dynamic>>[
            {
              'type': 'content_block_start',
              'index': 0,
              'content_block': {'type': 'thinking', 'thinking': ''},
            },
            {
              'type': 'content_block_delta',
              'index': 0,
              'delta': {'type': 'thinking_delta', 'thinking': 'analysis'},
            },
            {
              'type': 'content_block_delta',
              'index': 0,
              'delta': {'type': 'signature_delta', 'signature': 'sig'},
            },
            {'type': 'content_block_stop', 'index': 0},
            {
              'type': 'content_block_start',
              'index': 1,
              'content_block': {'type': 'text', 'text': ''},
            },
            {
              'type': 'content_block_delta',
              'index': 1,
              'delta': {'type': 'text_delta', 'text': '你好'},
            },
            {
              'type': 'content_block_delta',
              'index': 1,
              'delta': {
                'type': 'citations_delta',
                'citation': {'url': 'https://example.com'},
              },
            },
            {'type': 'content_block_stop', 'index': 1},
            {
              'type': 'message_delta',
              'delta': {'stop_reason': 'end_turn'},
            },
            {'type': 'message_stop'},
          ];
          return http.Response.bytes(
            utf8.encode(': keep-alive\r\n\r\n' + events.map(frame).join()),
            200,
            headers: {'content-type': 'text/event-stream; charset=utf-8'},
          );
        }),
      );
      addTearDown(client.close);
      List<Map<String, dynamic>>? blocks;
      final result = await client
          .streamReply(
            apiKey: 'test',
            history: history,
            thinking: true,
            webSearch: true,
            onComplete: (value) => blocks = value,
          )
          .join();
      expect(result, '你好');
      expect(blocks![0]['signature'], 'sig');
      expect(blocks![1]['citations'], isNotEmpty);
    },
  );

  test(
    'automatic limit omits max_tokens and truncation returns usable blocks',
    () async {
      final client = DeepSeekClient(
        client: MockClient((request) async {
          final body = jsonDecode(request.body) as Map;
          expect(body, isNot(contains('max_tokens')));
          expect(body, isNot(contains('system')));
          expect(body, isNot(contains('tools')));
          return http.Response(
            [
              frame({
                'type': 'content_block_start',
                'index': 0,
                'content_block': {'type': 'text', 'text': '第一段'},
              }),
              frame({
                'type': 'message_delta',
                'delta': {'stop_reason': 'max_tokens'},
              }),
              frame({'type': 'message_stop'}),
            ].join(),
            200,
            headers: {'content-type': 'text/event-stream; charset=utf-8'},
          );
        }),
      );
      addTearDown(client.close);
      String? stop;
      List<Map<String, dynamic>>? blocks;
      expect(
        await client
            .streamReply(
              apiKey: 'test',
              history: history,
              thinking: true,
              webSearch: false,
              onStop: (value) => stop = value,
              onComplete: (value) => blocks = value,
            )
            .join(),
        '第一段',
      );
      expect(stop, 'max_tokens');
      expect(blocks?.first['text'], '第一段');
    },
  );

  test(
    'continuation uses official assistant prefill and drops unsuccessful rounds',
    () async {
      final previous = ChatMessage(
        role: 'assistant',
        content: '前半段',
        status: MessageStatus.interrupted,
        stopReason: 'max_tokens',
        blocks: [
          {
            'type': 'thinking',
            'thinking': 'reasoning',
            'signature': 'signature',
          },
          {'type': 'text', 'text': '前半段'},
        ],
      );
      final client = DeepSeekClient(
        client: MockClient((request) async {
          final body = jsonDecode(request.body) as Map;
          final messages = body['messages'] as List;
          expect(messages.map((message) => message['role']), [
            'user',
            'assistant',
          ]);
          expect(messages.first['content'], '你好');
          expect(messages.last['content'][0]['signature'], 'signature');
          expect(messages.last['content'][1]['text'], '前半段');
          expect(body['max_tokens'], 24000);
          expect(body['output_config'], {'effort': 'low'});
          expect(body, isNot(contains('temperature')));
          return http.Response(
            frame({'type': 'message_stop'}),
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }),
      );
      addTearDown(client.close);
      await client
          .streamReply(
            apiKey: 'test',
            history: [
              ChatMessage(role: 'user', content: '失败轮次'),
              ChatMessage(
                role: 'assistant',
                content: '不应回传',
                status: MessageStatus.failed,
              ),
              ...history,
            ],
            thinking: true,
            webSearch: false,
            settings: const GenerationSettings(
              maxTokens: 24000,
              effort: 'low',
              sampling: SamplingMode.temperature,
              temperature: .7,
            ),
            prefix: ChatMessage.fromJson(previous.toJson()),
          )
          .join();
      previous.blocks.add({'type': 'server_tool_use'});
      expect(previous.canContinue, isFalse);
    },
  );

  test(
    'link reading is independent from search; document requests stay compatible',
    () async {
      var count = 0;
      final client = DeepSeekClient(
        client: MockClient((request) async {
          final body = jsonDecode(request.body) as Map;
          if (count++ == 0) {
            expect(body['tools'], [
              {'type': 'deepseek_read_url', 'name': 'deepseek_read_url'},
            ]);
            expect(body, isNot(contains('temperature')));
            expect(body, isNot(contains('top_p')));
          } else {
            expect(request.headers['anthropic-beta'], 'files-api-2025-04-14');
            expect(body, isNot(contains('tools')));
            expect(body, isNot(contains('safety_check')));
            expect(
              body['messages'].last['content'].first['source']['file_id'],
              'file-123',
            );
          }
          return http.Response(
            frame({'type': 'message_stop'}),
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }),
      );
      addTearDown(client.close);
      final effective = <GenerationSettings>[];
      client.onEffectiveSettings = effective.add;
      await client
          .streamReply(
            apiKey: 'test',
            history: [
              ChatMessage(role: 'user', content: '阅读 https://example.com'),
            ],
            thinking: false,
            webSearch: false,
            settings: const GenerationSettings(
              sampling: SamplingMode.temperature,
              temperature: .6,
            ),
          )
          .join();
      await client
          .streamReply(
            apiKey: 'test',
            history: [
              ChatMessage(
                role: 'user',
                content: '',
                attachments: ['notes.pdf'],
                blocks: [
                  {
                    'type': 'document',
                    'source': {'type': 'file', 'file_id': 'file-123'},
                  },
                ],
              ),
            ],
            thinking: true,
            webSearch: true,
          )
          .join();
      expect(count, 2);
      expect(effective[0].readLinks, isTrue);
      expect(effective[0].sampling, SamplingMode.automatic);
      expect(effective[1].search, isFalse);
      expect(effective[1].readLinks, isFalse);
      expect(effective[1].thinking, isTrue);
    },
  );

  test(
    'upload marks layout parsing and returns a document reference',
    () async {
      final client = DeepSeekClient(
        client: MockClient((request) async {
          expect(request.url.path, '/anthropic/v1/files');
          expect(request.headers['anthropic-beta'], 'files-api-2025-04-14');
          expect(request.body, contains('rich_layout_recognition'));
          expect(request.body, contains('filename="notes.pdf"'));
          return http.Response('{"id":"file-123"}', 200);
        }),
      );
      addTearDown(client.close);
      final result = await client.uploadFile(
        key: 'test',
        name: 'notes.pdf',
        image: false,
        bytes: Stream.value([37, 80, 68, 70]),
        length: 4,
      );
      expect(result, {
        'type': 'document',
        'source': {'type': 'file', 'file_id': 'file-123'},
      });
    },
  );

  test('EOF before message_stop is an error', () async {
    final client = DeepSeekClient(
      client: MockClient(
        (_) async => http.Response(
          frame({
            'type': 'content_block_start',
            'index': 0,
            'content_block': {'type': 'text', 'text': 'partial'},
          }),
          200,
          headers: {'content-type': 'text/event-stream'},
        ),
      ),
    );
    addTearDown(client.close);
    await expectLater(
      client
          .streamReply(
            apiKey: 'test',
            history: history,
            thinking: false,
            webSearch: false,
          )
          .join(),
      throwsA(
        isA<DeepSeekFailure>().having(
          (e) => e.kind,
          'kind',
          ReplyFailureKind.connection,
        ),
      ),
    );
  });

  test('unnamed server error is reported', () async {
    final client = DeepSeekClient(
      client: MockClient(
        (_) async => http.Response(
          frame({
            'error': {'message': 'generation timeout'},
          }),
          200,
          headers: {'content-type': 'text/event-stream'},
        ),
      ),
    );
    addTearDown(client.close);
    await expectLater(
      client
          .streamReply(
            apiKey: 'test',
            history: history,
            thinking: false,
            webSearch: false,
          )
          .join(),
      throwsException,
    );
  });

  test('restored pending messages are interrupted', () {
    final restored = ChatMessage.fromJson({
      'role': 'assistant',
      'content': '',
      'status': 'pending',
    });
    expect(restored.status, MessageStatus.interrupted);
  });
}
