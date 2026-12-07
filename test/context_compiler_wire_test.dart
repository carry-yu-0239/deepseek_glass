import 'dart:convert';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/api/context_compiler.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

ChatMessage user(String text, {String? kind}) => ChatMessage(
  role: 'user',
  content: text,
  attachments: kind == null
      ? []
      : [kind == 'image' ? 'notes.png' : 'notes.pdf'],
  blocks: [
    if (kind != null)
      {
        'type': kind,
        'source': {'type': 'file', 'file_id': 'history-$kind'},
      },
    {'type': 'text', 'text': text},
  ],
);

ChatMessage answer(String text) =>
    ChatMessage(role: 'assistant', content: text);

void main() {
  test(
    'tight budgets recall relevant older turns without cutting the current question',
    () {
      final current = user('alphaIndex 的边界条件是什么？');
      final result = const ContextCompiler(inputCap: 1800).compile([
        user('alphaIndex 检索约定'),
        answer('alphaIndex 只接受闭区间，边界条件见原说明。'),
        for (var i = 0; i < 35; i++) ...[
          user('别的事情 $i'),
          answer('近期自然语言' * 35),
        ],
        current,
      ], const GenerationSettings());
      expect(result.history.last, same(current));
      expect(
        result.history.any((message) => message.content.contains('只接受闭区间')),
        isTrue,
      );
      expect(result.manifest.historyOmitted, greaterThan(0));
      expect(
        result.manifest.estimatedInput,
        lessThanOrEqualTo(result.manifest.inputLimit),
      );
      expect(
        () => const ContextCompiler(
          inputCap: 700,
        ).compile([user('不可静默截断的当前输入' * 500)], const GenerationSettings()),
        throwsA(
          isA<ContextLimit>().having(
            (error) => error.reason,
            'reason',
            ContextLimitReason.mandatoryOverBudget,
          ),
        ),
      );
    },
  );

  test(
    'Pro can answer a text follow-up without resending an old image',
    () async {
      final payloads = <Map>[];
      final client = DeepSeekClient(
        client: MockClient((request) async {
          payloads.add(jsonDecode(request.body) as Map);
          return http.Response(
            'data: {"type":"message_stop"}\n\n',
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }),
      );
      addTearDown(client.close);
      await client
          .streamReply(
            apiKey: 'fixture',
            thinking: true,
            webSearch: false,
            settings: const GenerationSettings(model: 'deepseek-v4-pro'),
            history: [
              user('先看这张图', kind: 'image'),
              answer('历史答复的文字内容'),
              user('无关的新文字问题'),
            ],
          )
          .drain<void>();
      final encoded = jsonEncode(payloads.single);
      expect(encoded, isNot(contains('history-image')));
      expect(encoded, contains('历史答复的文字内容'));
      expect(encoded, contains('无关的新文字问题'));
    },
  );

  test(
    'historical PDF does not disable web unless the question explicitly needs it',
    () async {
      final payloads = <Map>[];
      final client = DeepSeekClient(
        client: MockClient((request) async {
          payloads.add(jsonDecode(request.body) as Map);
          return http.Response(
            'data: {"type":"message_stop"}\n\n',
            200,
            headers: {'content-type': 'text/event-stream'},
          );
        }),
      );
      addTearDown(client.close);
      Future<void> send(String body) => client
          .streamReply(
            apiKey: 'fixture',
            thinking: false,
            webSearch: true,
            history: [
              user('阅读上传文档', kind: 'document'),
              answer('这份资料是课程讲义。'),
              user(body),
            ],
          )
          .drain<void>();
      await send('请搜索今天的新闻');
      await send('请逐段分析之前上传的 PDF 原文');
      expect(jsonEncode(payloads[0]), isNot(contains('history-document')));
      expect(
        (payloads[0]['tools'] as List).first['type'],
        'deepseek_web_search',
      );
      expect(jsonEncode(payloads[1]), contains('history-document'));
      expect(payloads[1]['tools'], isNull);
    },
  );
}
