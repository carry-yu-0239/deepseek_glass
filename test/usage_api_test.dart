import 'dart:convert';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/models/usage.dart';
import 'package:deepseek_glass/models/web_reply_citation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response _eventStream(List<Map<String, dynamic>> events) => http.Response(
  events.map((event) => 'data: ${jsonEncode(event)}\n\n').join(),
  200,
  headers: {'content-type': 'text/event-stream; charset=utf-8'},
);

void main() {
  test(
    'keeps provider citations beside their streamed reply content',
    () async {
      final rows = <WebReplyCitation>[];
      final transport = DeepSeekClient(
        client: MockClient(
          (_) async => _eventStream([
            {
              'type': 'content_block_start',
              'index': 0,
              'content_block': {'type': 'text', 'text': ''},
            },
            {
              'type': 'content_block_delta',
              'index': 0,
              'delta': {'type': 'text_delta', 'text': '结论🧊。'},
            },
            {
              'type': 'content_block_delta',
              'index': 0,
              'delta': {
                'type': 'citations_delta',
                'citation': {
                  'url': 'https://example.com/source',
                  'title': '原文',
                },
              },
            },
            {
              'type': 'content_block_delta',
              'index': 0,
              'delta': {'type': 'text_delta', 'text': '\n\n另一个段落。'},
            },
            {
              'type': 'content_block_delta',
              'index': 0,
              'delta': {
                'type': 'citations_delta',
                'citation': {'url': 'javascript:ignore', 'title': '拒绝'},
              },
            },
            {'type': 'content_block_stop', 'index': 0},
            {'type': 'message_stop'},
          ]),
        ),
      )..onWebCitation = rows.add;
      addTearDown(transport.close);
      await transport
          .streamReply(
            apiKey: 'fixture',
            history: [ChatMessage(role: 'user', content: '说明')],
            thinking: false,
            webSearch: true,
          )
          .join();
      expect(rows.single.offset, '结论🧊。'.length);
      final reply = ChatMessage(
        role: 'assistant',
        content: '结论🧊。\n\n另一个段落。',
        webCitations: rows,
      );
      final restored = ChatMessage.fromJson(reply.toJson());
      expect(restored.webCitations.single.url, 'https://example.com/source');
      expect(restored.toApiJson().containsKey('webCitations'), isFalse);
    },
  );

  test(
    'uses integrated first-reply title and merges cumulative usage',
    () async {
      final snapshots = <DeepSeekUsage>[];
      final titles = <String>[];
      final client =
          DeepSeekClient(
              client: MockClient((request) async {
                final body = jsonDecode(request.body) as Map<String, dynamic>;
                expect(body['title'], {'enabled': true});
                expect(body['safety_check'], {'level': 'high'});
                expect(body['max_tokens'], 800);
                expect(body, isNot(contains('temperature')));
                return _eventStream([
                  {
                    'type': 'message_start',
                    'message': {
                      'usage': {
                        'input_tokens': 100,
                        'cache_read_input_tokens': 30,
                        'output_tokens': 0,
                      },
                    },
                  },
                  {
                    'type': 'content_block_start',
                    'index': 0,
                    'content_block': {'type': 'text', 'text': '你好'},
                  },
                  {
                    'type': 'message_delta',
                    'delta': {'stop_reason': null},
                    'usage': {'output_tokens': 12},
                  },
                  {
                    'type': 'message_delta',
                    'delta': {'stop_reason': 'end_turn', 'title': '  我的\n对话  '},
                    'usage': {
                      'output_tokens': 20,
                      'output_tokens_details': {
                        'thinking_tokens': 8,
                        'safety_tokens': 1,
                      },
                      'server_tool_use': {'tool_search': 2, 'tool_fetch': 3},
                    },
                  },
                  {'type': 'message_stop'},
                ]);
              }),
            )
            ..generateTitle = true
            ..onUsage = snapshots.add
            ..onTitle = titles.add;
      addTearDown(client.close);
      expect(
        await client
            .streamReply(
              apiKey: 'test-key',
              history: [ChatMessage(role: 'user', content: '问候')],
              thinking: false,
              webSearch: false,
              settings: const GenerationSettings(
                maxTokens: 800,
                sampling: SamplingMode.temperature,
                temperature: .4,
              ),
            )
            .join(),
        '你好',
      );
      expect(titles, ['我的 对话']);
      expect(snapshots.map((sample) => sample.output), [0, 12, 20]);
      expect(snapshots.last.cachedInput, 30);
      expect(snapshots.last.input, 130);
      expect(snapshots.last.thought, 8);
      expect(snapshots.last.safety, 1);
      expect(snapshots.last.total, 150);
      expect(snapshots.last.searches, 2);
      expect(snapshots.last.fetches, 3);
      expect(snapshots.first.incomplete, 1);
      expect(snapshots.last.incomplete, 0);

      final restored = DeepSeekUsage.fromJson(snapshots.last.toJson());
      // A fork and repeated cumulative observations are not new API requests.
      final combined = snapshots.first.plus(restored).plus(snapshots.last);
      expect(combined.requests, 1);
      expect(combined.total, 150);
      expect(combined.incomplete, 0);
    },
  );

  test(
    'honors document sampling and skips title when it would override it',
    () async {
      final client = DeepSeekClient(
        client: MockClient((request) async {
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['temperature'], .7);
          expect(body, isNot(contains('top_p')));
          expect(body, isNot(contains('title')));
          expect(body, isNot(contains('tools')));
          return _eventStream([
            {'type': 'message_stop'},
          ]);
        }),
      )..generateTitle = true;
      addTearDown(client.close);
      await client
          .streamReply(
            apiKey: 'test-key',
            history: [
              ChatMessage(
                role: 'user',
                content: 'https://example.org',
                blocks: [
                  {
                    'type': 'document',
                    'source': {'type': 'file', 'file_id': 'fixture'},
                  },
                ],
              ),
            ],
            thinking: false,
            webSearch: true,
            settings: const GenerationSettings(
              sampling: SamplingMode.temperature,
              temperature: .7,
            ),
          )
          .drain<void>();
    },
  );

  test('suppresses the title on a refused response', () async {
    final titles = <String>[];
    final client =
        DeepSeekClient(
            client: MockClient(
              (_) async => _eventStream([
                {
                  'type': 'message_delta',
                  'delta': {'stop_reason': 'refusal', 'title': '不应显示'},
                  'usage': {'output_tokens': 17},
                },
                {'type': 'message_stop'},
              ]),
            ),
          )
          ..generateTitle = true
          ..onTitle = titles.add;
    addTearDown(client.close);
    await expectLater(
      client.streamReply(
        apiKey: 'test-key',
        history: [ChatMessage(role: 'user', content: 'fixture')],
        thinking: true,
        webSearch: false,
      ),
      emitsError(isA<DeepSeekFailure>()),
    );
    expect(titles, isEmpty);
  });

  test(
    'queries the balance endpoint with auth and preserves decimal strings',
    () async {
      final client = DeepSeekClient(
        client: MockClient((request) async {
          expect(
            request.url.toString(),
            'https://api.deepseek.com/user/balance',
          );
          expect(request.headers['Authorization'], 'Bearer fake-account-key');
          return http.Response(
            jsonEncode({
              'is_available': true,
              'balance_infos': [
                {
                  'currency': 'CNY',
                  'total_balance': '110.0200',
                  'granted_balance': '10.00',
                  'topped_up_balance': '100.0200',
                },
              ],
            }),
            200,
          );
        }),
      );
      addTearDown(client.close);
      final balance = await client.fetchBalance('fake-account-key');
      expect(balance.available, true);
      expect(balance.currencies.single.code, 'CNY');
      expect(balance.currencies.single.total, '110.0200');
    },
  );

  test(
    'uses Beijing rate periods and represents their crossover as a range',
    () {
      DeepSeekUsageRecord sample(String id, DateTime start, {DateTime? end}) =>
          DeepSeekUsageRecord(
            id: id,
            model: 'deepseek-flash',
            startedAt: start,
            reportedAt: end ?? start,
            uncachedInput: 1000000,
            cachedInput: 1000000,
            output: 1000000,
            // These are already part of output, not additional billable tokens.
            thought: 500000,
            safety: 10,
            searches: 10,
            fetches: 4,
            complete: true,
          );
      final businessDay = DateTime.utc(2026, 12, 3, 1, 1);
      final weekend = DateTime.utc(2026, 12, 5, 1, 1);
      final high = sample('r1', businessDay);
      final low = sample('r2', weekend);
      final crossover = sample(
        'r3',
        DateTime.utc(2026, 12, 3, 0, 59),
        end: businessDay,
      );
      expect(high.cost!.minimumCny, closeTo(10.04, 1e-9));
      expect(low.cost!.maximumCny, closeTo(5.02, 1e-9));
      expect(crossover.cost!.maximumCny, closeTo(10.04, 1e-9));
      expect(crossover.cost!.minimumCny, closeTo(5.02, 1e-9));
      final continued = DeepSeekUsage([high]).plus(DeepSeekUsage([low]));
      expect(continued.requests, 2);
      expect(continued.total, 6000000);
      expect(continued.cost!.maximumCny, closeTo(15.06, 1e-9));
    },
  );
}
