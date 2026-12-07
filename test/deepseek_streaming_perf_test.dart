import 'dart:convert';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/reply_failure.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

List<int> _frame(Map<String, Object?> event) =>
    utf8.encode('data: ${jsonEncode(event)}\n\n');

MockClient _streaming(Iterable<Map<String, Object?>> events) =>
    MockClient.streaming((_, body) async {
      await body.drain<void>();
      return http.StreamedResponse(
        Stream.fromIterable(events.map(_frame)),
        200,
        headers: {'content-type': 'text/event-stream'},
      );
    });

Map<String, Object?> _start(int index, Map<String, Object?> block) => {
  'type': 'content_block_start',
  'index': index,
  'content_block': block,
};

Map<String, Object?> _delta(int index, Map<String, Object?> value) => {
  'type': 'content_block_delta',
  'index': index,
  'delta': value,
};

Map<String, Object?> _stop(int index) => {
  'type': 'content_block_stop',
  'index': index,
};

void main() {
  final history = [ChatMessage(role: 'user', content: 'fixture')];

  test(
    'long streams notify structural changes without a snapshot per text fragment',
    () async {
      const chunks = 15000;
      const fragment = '这是一段较长的文本。 ';
      const prefix = '开始：';
      final expected = prefix + List.filled(chunks, fragment).join();
      Iterable<Map<String, Object?>> events() sync* {
        yield _start(0, {'type': 'text', 'text': prefix});
        for (var i = 0; i < chunks; i++) {
          yield _delta(0, {'type': 'text_delta', 'text': fragment});
        }
        yield _stop(0);
        yield {'type': 'message_stop'};
      }

      final observed = <DeepSeekBlockUpdate>[];
      final snapshots = <List<Map<String, dynamic>>>[];
      final client = DeepSeekClient(client: _streaming(events()))
        ..onBlockUpdate = observed.add;
      addTearDown(client.close);
      var receivedChunks = 0;
      final output = StringBuffer();
      await for (final fragment in client.streamReply(
        apiKey: 'fixture',
        history: history,
        thinking: false,
        webSearch: false,
        onComplete: snapshots.add,
      )) {
        receivedChunks++;
        output.write(fragment);
        if (receivedChunks == 120) {
          final paint = observed.single.snapshot(includeText: false);
          expect(paint.single.containsKey('text'), false);
          expect(paint.single['type'], 'text');
        }
      }
      expect(receivedChunks, chunks + 1);
      expect(output.toString(), expected);
      expect(observed.length, 2, reason: 'only text block start and stop');
      expect(snapshots.single.single['text'], expected);
      expect(observed.last.snapshot().single['text'], expected);
    },
  );

  test(
    'live checkpoint preserves reasoning, tools and sources on disconnect',
    () async {
      final events = [
        _start(0, {'type': 'thinking', 'thinking': '前'}),
        _delta(0, {'type': 'thinking_delta', 'thinking': '思'}),
        _delta(0, {'type': 'signature_delta', 'signature': 'secure'}),
        _delta(0, {'type': 'signature_delta', 'signature': '-sig'}),
        _stop(0),
        _start(2, {'type': 'server_tool_use', 'name': 'deepseek_read_url'}),
        _delta(2, {'type': 'input_json_delta', 'partial_json': '{"u'}),
        _delta(2, {
          'type': 'input_json_delta',
          'partial_json': 'rl":"fixture"}',
        }),
        _stop(2),
        _start(3, {'type': 'text', 'text': ''}),
        _delta(3, {'type': 'text_delta', 'text': '正文'}),
        _delta(3, {
          'type': 'citations_delta',
          'citation': {'url': 'https://example.org', 'title': '例文'},
        }),
        _delta(3, {'type': 'text_delta', 'text': '结束'}),
      ];
      final types = <String?>[];
      DeepSeekBlockUpdate? latest;
      final client = DeepSeekClient(client: _streaming(events))
        ..onBlockUpdate = (event) {
          if (event.blockType == 'server_tool_use') types.add(event.toolName);
          latest = event;
        };
      addTearDown(client.close);

      await expectLater(
        client.streamReply(
          apiKey: 'fixture',
          history: history,
          thinking: true,
          webSearch: false,
        ),
        emitsInOrder([
          '正文',
          '结束',
          emitsError(
            isA<DeepSeekFailure>().having(
              (e) => e.kind,
              'kind',
              ReplyFailureKind.connection,
            ),
          ),
        ]),
      );

      expect(types, ['deepseek_read_url', 'deepseek_read_url']);
      final display = latest!.snapshot(includeText: false);
      final full = latest!.snapshot();
      expect(display.last.containsKey('text'), false);
      expect(display.last['citations'], [
        {'url': 'https://example.org', 'title': '例文'},
      ]);
      expect(full[0]['thinking'], '前思');
      expect(full[0]['signature'], 'secure-sig');
      expect(full[1]['input'], {'url': 'fixture'});
      expect(full[1].containsKey('_partial_json'), false);
      expect(full[2]['text'], '正文结束');
    },
  );

  test(
    'legacy progress callback still receives full frozen text snapshots',
    () async {
      final client = DeepSeekClient(
        client: _streaming([
          _start(0, {'type': 'text', 'text': 'A'}),
          _delta(0, {'type': 'text_delta', 'text': 'B'}),
          _delta(0, {'type': 'text_delta', 'text': 'C'}),
          _stop(0),
          {'type': 'message_stop'},
        ]),
      );
      addTearDown(client.close);
      final snapshots = <List<Map<String, dynamic>>>[];
      expect(
        await client
            .streamReply(
              apiKey: 'fixture',
              history: history,
              thinking: false,
              webSearch: false,
              onProgress: snapshots.add,
            )
            .join(),
        'ABC',
      );
      expect(snapshots.map((blocks) => blocks.single['text']), [
        'A',
        'AB',
        'ABC',
        'ABC',
      ]);
    },
  );
}
