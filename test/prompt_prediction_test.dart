import 'dart:async';
import 'dart:convert';

import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/usage.dart';
import 'package:deepseek_glass/services/prompt_prediction.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _QueuedPredictionClient extends PromptPredictionClient {
  final requests =
      <
        ({
          String user,
          String assistant,
          String draft,
          Future<void>? abort,
          Completer<List<String>> reply,
        })
      >[];

  @override
  Future<List<String>> suggest({
    required String apiKey,
    required String lastUser,
    required String lastAssistant,
    required String draft,
    Future<void>? abortTrigger,
  }) {
    final reply = Completer<List<String>>();
    requests.add((
      user: lastUser,
      assistant: lastAssistant,
      draft: draft,
      abort: abortTrigger,
      reply: reply,
    ));
    return reply.future;
  }
}

http.Response _response(
  Object? body, {
  String reason = 'stop',
  bool plain = false,
}) => http.Response.bytes(
  utf8.encode(
    jsonEncode({
      'choices': [
        {
          'finish_reason': reason,
          'message': {'content': plain ? body : jsonEncode(body)},
        },
      ],
    }),
  ),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  final history = [
    ChatMessage(role: 'user', content: '旧题禁止上传'),
    ChatMessage(role: 'assistant', content: '旧答禁止上传'),
    ChatMessage(role: 'user', content: '现在问'),
    ChatMessage(
      role: 'assistant',
      content: '现在答',
      blocks: [
        {'type': 'thinking', 'thinking': '隐含推理禁止上传'},
      ],
    ),
  ];

  test(
    'completions events classify real usage and leave missing amounts unknown',
    () async {
      final metering = <DeepSeekUsageRecord>[];
      var calls = 0;
      final client = PromptPredictionClient(
        client: MockClient((_) async {
          final response = _response('补全句。', plain: true);
          final body = jsonDecode(utf8.decode(response.bodyBytes)) as Map;
          if (calls++ == 0)
            body['usage'] = {
              'prompt_tokens': 120,
              'prompt_cache_hit_tokens': 25,
              'prompt_cache_miss_tokens': 95,
              'completion_tokens': 7,
            };
          return http.Response.bytes(utf8.encode(jsonEncode(body)), 200);
        }),
      )..onUsage = metering.add;
      addTearDown(client.close);
      for (var i = 0; i < 2; i++) {
        await client.suggest(
          apiKey: 'fixture',
          lastUser: '',
          lastAssistant: '',
          draft: '解释',
        );
      }
      expect(metering, hasLength(2));
      expect(metering.first.cachedInput, 25);
      expect(metering.first.uncachedInput, 95);
      expect(metering.first.output, 7);
      expect(metering.first.complete, isTrue);
      expect(metering.last.measured, isFalse);
      expect(metering.last.cost, isNull);
      final parts = DeepSeekUsage.fromJson(
        DeepSeekUsage([...metering, metering.first]).toJson(),
      ).forPurpose(DeepSeekUsagePurpose.prediction);
      expect(parts.requests, 2);
      expect(parts.unmeasured, 1);
      expect(parts.total, 127);
      expect(parts.cost, isNull);
      expect(parts.measuredOnly.cost, isNotNull);
    },
  );

  testWidgets(
    'dispatch rechecks live consent; late optional output never displays',
    (tester) async {
      final remote = _QueuedPredictionClient();
      final controller = PromptPredictionController(
        client: remote,
        debounce: const Duration(milliseconds: 50),
        minimumInterval: Duration.zero,
      );
      addTearDown(controller.dispose);
      var permitted = true;
      void update(String draft) => controller.update(
        apiKey: 'fixture',
        history: history,
        draft: draft,
        enabled: true,
        canDispatch: () => permitted,
      );
      update('不再外发');
      permitted = false;
      await tester.pump(const Duration(milliseconds: 100));
      expect(remote.requests, isEmpty);
      permitted = true;
      update('允许这一段');
      await tester.pump(const Duration(milliseconds: 100));
      expect(remote.requests, hasLength(1));
      permitted = false;
      remote.requests.single.reply.complete(['不应显示']);
      await tester.pump();
      expect(controller.suggestions, isEmpty);
    },
  );

  test(
    'uses no-thinking Flash with bounded text and accepts legacy provider JSON',
    () async {
      final large = List.filled(4000, '🌊').join();
      final client = PromptPredictionClient(
        client: MockClient((request) async {
          expect(
            request.url.toString(),
            'https://api.deepseek.com/chat/completions',
          );
          expect(request.headers['Authorization'], 'Bearer test-key');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body['model'], 'deepseek-flash');
          expect(body['thinking'], {'type': 'disabled'});
          expect(body['max_tokens'], 48);
          expect(body['stream'], false);
          expect(body.containsKey('tools'), false);
          expect(body, isNot(contains('response_format')));
          final messages = body['messages'] as List;
          expect(messages.length, 2);
          final context = jsonDecode(messages.last['content'] as String) as Map;
          final user = context['last_user'] as String;
          final reply = context['last_assistant'] as String;
          final draft = context['draft'] as String;
          expect(user.runes.length, lessThanOrEqualTo(160));
          expect(reply.runes.length, lessThanOrEqualTo(260));
          expect(draft.runes.length, lessThanOrEqualTo(110));
          expect(reply.startsWith('最近答案'), true);
          expect(reply.endsWith('结论'), true);
          expect(request.body, isNot(contains('test-key')));
          return _response({
            'suggestions': [' 的第二段？？', '的第二段?', ' 另一个案例。'],
          });
        }),
      );
      addTearDown(client.close);
      final suggestions = await client.suggest(
        apiKey: 'test-key',
        lastUser: '最近问题$large',
        lastAssistant: '最近答案${large}结论',
        draft: '初始草稿$large',
      );
      expect(suggestions, [' 的第二段？', ' 另一个案例。']);
    },
  );

  test(
    'a fresh typed draft sends no context and accepts plain suffix',
    () async {
      var calls = 0;
      final client = PromptPredictionClient(
        client: MockClient((request) async {
          calls++;
          final body = jsonDecode(request.body) as Map;
          final messages = body['messages'] as List;
          expect(jsonDecode(messages.last['content'] as String), {
            'draft': 'How do I',
          });
          expect(body['thinking'], {'type': 'disabled'});
          return _response(' connect this to Flutter?', plain: true);
        }),
      );
      addTearDown(client.close);

      expect(
        await client.suggest(
          apiKey: 'x',
          lastUser: '',
          lastAssistant: '',
          draft: '   ',
        ),
        isEmpty,
      );
      expect(calls, 0);
      expect(
        await client.suggest(
          apiKey: 'x',
          lastUser: 'unpaired question',
          lastAssistant: '',
          draft: 'How do I',
        ),
        [' connect this to Flutter?'],
      );
      expect(calls, 1);
    },
  );

  test('accepts a fenced JSON reply but does not expose broken JSON', () async {
    var calls = 0;
    final client = PromptPredictionClient(
      client: MockClient((request) async {
        final payload = jsonDecode(request.body) as Map;
        final messages = payload['messages'] as List;
        expect(jsonDecode(messages.last['content'] as String), {
          'last_user': '问题',
          'last_assistant': '回答',
        });
        return _response(
          calls++ == 0
              ? '```json\n{"suggestions":["能对比两种做法吗？"]}\n```'
              : '{"suggestions":',
          plain: true,
        );
      }),
    );
    addTearDown(client.close);
    Future<List<String>> ask() => client.suggest(
      apiKey: 'x',
      lastUser: '问题',
      lastAssistant: '回答',
      draft: '',
    );
    expect(await ask(), ['能对比两种做法吗？']);
    expect(await ask(), isEmpty);
  });

  test('strips exact echoed prefixes and caps deduped suggestions', () {
    expect(
      normalizePromptSuggestions({
        'suggestions': ['“再举一例”', '• 再举一例？', '1. 请展开第二点', '略过'],
      }, exclude: const []),
      ['再举一例', '请展开第二点'],
    );
    expect(
      normalizePromptSuggestions(
        {
          'suggestions': ['How to do that?', 'How to do that??', 'How to'],
        },
        exclude: const ['How to'],
        draft: 'How to',
      ),
      [' do that?'],
    );
  });

  test('optional request returns empty on cutoff and on timeout', () async {
    final truncated = PromptPredictionClient(
      client: MockClient(
        (_) async => _response({
          'suggestions': ['已截断，不显示'],
        }, reason: 'length'),
      ),
    );
    addTearDown(truncated.close);
    expect(
      await truncated.suggest(
        apiKey: 'x',
        lastUser: 'a',
        lastAssistant: 'b',
        draft: '',
      ),
      isEmpty,
    );

    final observedAbort = Completer<void>();
    final hung = PromptPredictionClient(
      timeout: const Duration(milliseconds: 20),
      client: MockClient.streaming((request, _) {
        final abort = (request as http.AbortableRequest).abortTrigger!;
        unawaited(abort.then((_) => observedAbort.complete()));
        return Completer<http.StreamedResponse>().future;
      }),
    );
    addTearDown(hung.close);
    expect(
      await hung.suggest(
        apiKey: 'x',
        lastUser: 'a',
        lastAssistant: 'b',
        draft: '',
      ),
      isEmpty,
    );
    await observedAbort.future.timeout(const Duration(seconds: 1));
  });

  testWidgets('requires opt-in, debounces and discards stale results', (
    tester,
  ) async {
    final queued = _QueuedPredictionClient();
    final controller = PromptPredictionController(
      client: queued,
      debounce: const Duration(milliseconds: 100),
      minimumInterval: Duration.zero,
    );
    addTearDown(controller.dispose);

    controller.update(apiKey: 'fixture', history: history, draft: '');
    await tester.pump(const Duration(milliseconds: 180));
    expect(queued.requests, isEmpty, reason: 'must opt in');
    controller.update(
      apiKey: 'fixture',
      history: const [],
      draft: '   ',
      enabled: true,
    );
    await tester.pump(const Duration(milliseconds: 180));
    expect(queued.requests, isEmpty, reason: 'no context and blank draft');

    void update(String draft) => controller.update(
      apiKey: 'fixture',
      history: history,
      draft: draft,
      enabled: true,
    );
    update('提');
    await tester.pump(const Duration(milliseconds: 60));
    update('提问  ');
    await tester.pump(const Duration(milliseconds: 60));
    expect(queued.requests, isEmpty);
    await tester.pump(const Duration(milliseconds: 41));
    expect(queued.requests, hasLength(1));
    final first = queued.requests.single;
    expect(first.user, '现在问');
    expect(first.assistant, '现在答');
    expect(first.draft, '提问');

    var aborted = false;
    unawaited(first.abort!.then((_) => aborted = true));
    update('再问 ');
    await tester.pump(const Duration(milliseconds: 101));
    expect(aborted, true);
    expect(queued.requests, hasLength(2));
    first.reply.complete(['已经过时']);
    await tester.pump();
    expect(controller.suggestions, isEmpty);

    final second = queued.requests.last;
    second.reply.complete(['具体例子？']);
    await tester.pump();
    expect(controller.suggestions, ['再问 具体例子？']);
    update('再问  ');
    expect(controller.suggestions, [
      '再问  具体例子？',
    ], reason: 'all exact draft characters remain as prefix');
    await tester.pump(const Duration(milliseconds: 101));
    expect(queued.requests, hasLength(2), reason: 'equivalent bounded input');

    controller.clear();
    expect(controller.suggestions, isEmpty);
    update('再问');
    expect(controller.suggestions, ['再问具体例子？']);
    await tester.pump(const Duration(milliseconds: 101));
    expect(
      queued.requests,
      hasLength(2),
      reason: 'only short-lived bounded cache reused',
    );
  });

  testWidgets(
    'fresh drafts trigger and rich context still enables a blank follow-up',
    (tester) async {
      final queued = _QueuedPredictionClient();
      final controller = PromptPredictionController(
        client: queued,
        debounce: const Duration(milliseconds: 30),
        minimumInterval: Duration.zero,
      );
      addTearDown(controller.dispose);
      void update(
        List<ChatMessage> current,
        String draft, {
        bool enabled = true,
      }) => controller.update(
        apiKey: 'fixture',
        history: current,
        draft: draft,
        enabled: enabled,
      );

      update(const [], 'How would I ');
      await tester.pump(const Duration(milliseconds: 31));
      final fresh = queued.requests.single;
      expect(
        (fresh.user, fresh.assistant, fresh.draft),
        ('', '', 'How would I'),
      );
      fresh.reply.complete([' start?']);
      await tester.pump();
      expect(controller.suggestions, ['How would I start?']);

      update(history, '');
      await tester.pump(const Duration(milliseconds: 31));
      final followUp = queued.requests.last;
      expect(queued.requests.length, 2);
      expect(
        (followUp.user, followUp.assistant, followUp.draft),
        ('现在问', '现在答', ''),
      );
      followUp.reply.complete(['能把第二点展开吗？']);
      await tester.pump();
      expect(controller.suggestions, ['能把第二点展开吗？']);

      update([
        ChatMessage(role: 'user', content: '不应上传'),
        ChatMessage(
          role: 'assistant',
          content: '未完成',
          status: MessageStatus.interrupted,
        ),
      ], '后续草稿');
      await tester.pump(const Duration(milliseconds: 31));
      final unfinished = queued.requests.last;
      expect(
        (unfinished.user, unfinished.assistant, unfinished.draft),
        ('', '', '后续草稿'),
      );
      update(const [], '后续草稿', enabled: false);
      unfinished.reply.complete(['不应展示']);
      await tester.pump(const Duration(milliseconds: 31));
      expect(controller.suggestions, isEmpty);
    },
  );
}
