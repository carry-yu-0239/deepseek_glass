import 'dart:async';
import 'dart:convert';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/ui/message_bubble.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _foreground = '前台片段';
const _background = '后台增量';
const _thinking = '正在校对的中间推理';
const _afterCheckpoint = '下一段已到达';

void main() {
  testWidgets(
    'background streaming checkpoints full blocks without repainting the other chat',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1080, 840);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final clock = tester.binding.clock;
      final store = _CheckpointStore(clock.now);
      final sse = StreamController<List<int>>();
      addTearDown(() {
        if (!sse.isClosed) unawaited(sse.close());
      });
      DateTime? firstRequest;
      void emit(Map<String, Object?> event) {
        sse.add(utf8.encode('data: ${jsonEncode(event)}\n\n'));
      }

      Future<void> pumpUntil(bool Function() ready) async {
        for (var i = 0; i < 40 && !ready(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 3)),
          );
          await tester.pump(const Duration(milliseconds: 10));
        }
        expect(ready(), isTrue);
      }

      Future<void> advanceTo(Duration elapsed) async {
        final remaining = firstRequest!.add(elapsed).difference(clock.now());
        expect(remaining, greaterThanOrEqualTo(Duration.zero));
        await tester.pump(remaining);
        await tester.pump();
      }

      List<MessageBubble> bubbles() =>
          tester.widgetList<MessageBubble>(find.byType(MessageBubble)).toList();

      Future<void> chooseChat(String id) async {
        await tester.tap(find.byKey(ValueKey(('history-row', id))));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 420));
        await tester.pump();
      }

      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: store,
          clientFactory: () => DeepSeekClient(
            client: MockClient.streaming((_, body) async {
              await body.drain<void>();
              firstRequest = clock.now();
              return http.StreamedResponse(
                sse.stream,
                200,
                headers: {'content-type': 'text/event-stream'},
              );
            }),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('composer-input')),
        '甲会话的独立提问',
      );
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      await pumpUntil(() => firstRequest != null);
      emit({
        'type': 'content_block_start',
        'index': 0,
        'content_block': {'type': 'text', 'text': _foreground},
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 45));
      expect(bubbles().last.message.content, isEmpty);
      await tester.pump(const Duration(milliseconds: 25));
      expect(bubbles().last.message.content, _foreground);
      await chooseChat('b');
      expect(bubbles().single.message.content, '乙会话的已有内容');
      final unchangedBubble = bubbles().single;
      final previousSaveCount = store.writes.length;

      emit({
        'type': 'content_block_delta',
        'index': 0,
        'delta': {'type': 'text_delta', 'text': _background},
      });
      emit({'type': 'content_block_stop', 'index': 0});
      emit({
        'type': 'content_block_start',
        'index': 1,
        'content_block': {'type': 'thinking', 'thinking': ''},
      });
      emit({
        'type': 'content_block_delta',
        'index': 1,
        'delta': {'type': 'thinking_delta', 'thinking': _thinking},
      });
      await tester.pump();
      await advanceTo(const Duration(milliseconds: 4600));
      expect(store.writes, hasLength(previousSaveCount));
      expect(bubbles().single, same(unchangedBubble));
      expect(store.reply('a')['content'], _foreground);

      await advanceTo(const Duration(milliseconds: 5250));
      expect(store.writes, hasLength(previousSaveCount + 1));
      final checkpoint = store.reply('a');
      expect(checkpoint['status'], 'streaming');
      expect(checkpoint['content'], '$_foreground$_background');
      expect(checkpoint['blocks'], [
        {'type': 'text', 'text': '$_foreground$_background'},
        {'type': 'thinking', 'thinking': _thinking},
      ]);
      expect(store.writes.last.activeId, 'b');
      expect(store.reply('b')['content'], '乙会话的已有内容');
      expect(bubbles().single, same(unchangedBubble));

      emit({'type': 'content_block_stop', 'index': 1});
      emit({
        'type': 'content_block_start',
        'index': 2,
        'content_block': {'type': 'text', 'text': _afterCheckpoint},
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 180));
      expect(store.writes, hasLength(previousSaveCount + 1));
      expect(bubbles().single, same(unchangedBubble));
      await chooseChat('a');
      expect(
        bubbles().last.message.content,
        '$_foreground$_background$_afterCheckpoint',
      );
      expect(bubbles().last.message.status, MessageStatus.streaming);
      expect(bubbles().last.message.blocks[1]['thinking'], _thinking);

      emit({'type': 'content_block_stop', 'index': 2});
      emit({
        'type': 'message_delta',
        'delta': {'stop_reason': 'end_turn'},
      });
      emit({'type': 'message_stop'});
      unawaited(sse.close());
      await pumpUntil(() => store.reply('a')['status'] == 'completed');
      expect(
        store.reply('a')['content'],
        '$_foreground$_background$_afterCheckpoint',
      );
      expect(store.reply('a')['id'], checkpoint['id']);
      expect(store.reply('a')['versionId'], checkpoint['versionId']);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );
}

class _CheckpointStore extends LocalStore {
  _CheckpointStore(this.now);
  final DateTime Function() now;
  final writes =
      <({DateTime at, String activeId, List<Map<String, dynamic>> sessions})>[];

  Map<String, dynamic> reply(String id) {
    final session = writes.last.sessions.singleWhere((row) => row['id'] == id);
    return (session['messages'] as List).last as Map<String, dynamic>;
  }

  @override
  Future<String?> readApiKey() async => 'fixture-no-network';

  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (
    sessions: [
      ChatSession(id: 'a', name: '甲会话'),
      ChatSession(
        id: 'b',
        name: '乙会话',
        messages: [ChatMessage(role: 'user', content: '乙会话的已有内容')],
      ),
    ],
    activeId: 'a',
  );

  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) async {
    writes.add((
      at: now(),
      activeId: activeId,
      sessions: [
        for (final session in sessions)
          jsonDecode(jsonEncode(session.toJson())) as Map<String, dynamic>,
      ],
    ));
  }
}
