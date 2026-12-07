import 'dart:convert';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/api/request_policy.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/message_quote.dart';
import 'package:deepseek_glass/models/request_evidence.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test(
    'quotes preserve an exact Unicode span and require its source revision',
    () {
      const origin = MessageOrigin('source', 'v2');
      const raw = '维度🧭与方向\n向量';
      final quote = MessageQuote.capture(origin, raw, 2, 7);
      expect(quote.text, '🧭与方向');
      expect(MessageQuote.fromJson(quote.toJson()).matches(raw), isTrue);
      expect(quote.matches('修订$raw'), isFalse);
      expect(
        () => MessageQuote.capture(origin, raw, 3, 7),
        throwsFormatException,
      );
      final question = ChatMessage(
        role: 'user',
        content: '请解释',
        messageQuotes: [quote],
        requestEvidence: RequestEvidence(messageSources: [origin]),
      );
      expect(
        RequestPolicy(
          projectId: null,
          allowedWorkspaceIds: [],
        ).allowsQuestion(question),
        isFalse,
      );
      expect(
        RequestPolicy(
          projectId: null,
          allowedWorkspaceIds: [],
          hasMessageSource: (source) => source == origin,
        ).allowsQuestion(question),
        isTrue,
      );
    },
  );

  testWidgets(
    'reply quote is explicit, sent with a default question and recorded',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(440, 860);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _QuoteStore();
      final sent = <Map>[];
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: store,
          clientFactory: () => DeepSeekClient(
            client: MockClient.streaming((_, stream) async {
              sent.add(jsonDecode(await stream.bytesToString()) as Map);
              return http.StreamedResponse(
                Stream.fromIterable([
                  for (final frame in [
                    {
                      'type': 'content_block_start',
                      'index': 0,
                      'content_block': {'type': 'text', 'text': '追问答复'},
                    },
                    {'type': 'content_block_stop', 'index': 0},
                    {
                      'type': 'message_delta',
                      'delta': {'stop_reason': 'end_turn'},
                    },
                    {'type': 'message_stop'},
                  ])
                    utf8.encode('data: ${jsonEncode(frame)}\n\n'),
                ]),
                200,
                headers: {'content-type': 'text/event-stream'},
              );
            }),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final action = find.byKey(const ValueKey(('quote-reply', 'reply')));
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('quote-selectable-source')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('quote-use-selection')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey(('draft-message-quote', 0))),
        findsOneWidget,
      );
      expect(sent, isEmpty);

      // Changing the revision after selection must stop the pending dispatch.
      final original = store.chat.messages.last;
      store.chat.messages[1] = ChatMessage(
        id: original.id,
        versionId: 'changed',
        role: 'assistant',
        content: '正文已经更新。',
        requestEvidence: RequestEvidence(),
      );
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      expect(find.textContaining('原文已移除或版本已变更'), findsOneWidget);

      store.chat.messages[1] = original;
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      for (
        var i = 0;
        i < 30 &&
            (sent.isEmpty ||
                store.chat.messages.last.status != MessageStatus.completed);
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(sent, hasLength(1));
      expect(store.chat.messages.last.status, MessageStatus.completed);
      await tester.pumpAndSettle();
      final wire = jsonEncode((sent.single['messages'] as List).last);
      expect(wire, contains('请解释我选中的内容'));
      expect(wire, contains('Q1'));
      expect(wire, contains('助手先前的说法不是原始证据'));
      expect(wire, contains('原始回答 🧭'));
      expect(wire, isNot(contains('messageSources')));
      final question = store.chat.messages[2];
      expect(
        question.messageQuotes.single.origin,
        const MessageOrigin('reply', 'v1'),
      );
      expect(store.chat.messages.last.requestEvidence!.messageSources, {
        const MessageOrigin('reply', 'v1'),
      });
      expect(
        find.byKey(const ValueKey(('draft-message-quote', 0))),
        findsNothing,
      );
    },
  );
}

class _QuoteStore extends LocalStore {
  final chat = ChatSession(
    id: 'quote-chat',
    name: '学习',
    messages: [
      ChatMessage(role: 'user', content: '提问'),
      ChatMessage(
        id: 'reply',
        versionId: 'v1',
        role: 'assistant',
        content: '原始回答 🧭',
        requestEvidence: RequestEvidence(),
      ),
    ],
  );
  @override
  Future<String?> readApiKey() async => 'fixture';
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (sessions: [chat], activeId: chat.id);
  @override
  Future<void> saveSessions(
    List<ChatSession> sessions,
    String activeId,
  ) async {}
}
