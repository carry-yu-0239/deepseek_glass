import 'dart:convert';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/models/knowledge_entry.dart';
import 'package:deepseek_glass/models/message_quote.dart';
import 'package:deepseek_glass/models/request_evidence.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _id = '3dddb434-73b6-4ec9-81b4-57ee7caea2ff';
const _text = '不进入新对话的前文。只引用这一段。未选中的后文。';
const _selected = '只引用这一段。';

void main() {
  testWidgets(
    'restored explicit collection quote checks the live source before transport',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(440, 860);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _KnowledgeFixture();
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
                      'content_block': {'type': 'text', 'text': '收到摘录'},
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
      expect(
        find.byKey(const ValueKey(('draft-message-quote', 0))),
        findsOneWidget,
      );
      final original = store.source.messages.last;
      store.source.messages[1] = ChatMessage(
        role: 'assistant',
        id: 'reply',
        versionId: 'revoked',
        content: _text,
        requestEvidence: RequestEvidence(),
      );
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      expect(find.textContaining('原文已移除或版本已变更'), findsOneWidget);
      store.source.messages[1] = original;
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      for (
        var i = 0;
        i < 45 &&
            (sent.isEmpty ||
                store.target.messages.last.status != MessageStatus.completed);
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 40));
      }
      expect(sent, hasLength(1));
      expect(store.target.messages.last.status, MessageStatus.completed);
      await tester.pumpAndSettle();
      final wire = jsonEncode(sent.single['messages']);
      expect(wire, contains(_selected));
      expect(wire, isNot(contains('不进入新对话的前文')));
      expect(wire, isNot(contains('未选中的后文')));
      expect(wire, isNot(contains('另一个对话里的私人问题')));
      expect(wire, isNot(contains(_id)));
      expect(
        store
            .target
            .messages
            .last
            .requestEvidence
            ?.messageSources
            .single
            .knowledgeId,
        _id,
      );
    },
  );
}

class _KnowledgeFixture extends LocalStore {
  final target = ChatSession(id: 'target');
  final source = ChatSession(
    id: 'source',
    messages: [
      ChatMessage(role: 'user', content: '另一个对话里的私人问题'),
      ChatMessage(
        role: 'assistant',
        id: 'reply',
        versionId: 'v1',
        content: _text,
        requestEvidence: RequestEvidence(),
      ),
    ],
  );
  static final _index = _text.indexOf(_selected);

  MessageQuote _quote(MessageOrigin origin) =>
      MessageQuote.capture(origin, _text, _index, _index + _selected.length);

  @override
  Future<String?> readApiKey() async => 'fixture';

  @override
  Future<List<KnowledgeEntry>> readKnowledge() async => [
    KnowledgeEntry(
      id: _id,
      sourceChatId: 'source',
      blockId: 'reply:0',
      quote: _quote(const MessageOrigin('reply', 'v1')),
      title: '知识卡',
      savedAt: DateTime.utc(2026, 12, 7),
    ),
  ];

  @override
  Map<String, DraftSnapshot> get draftSnapshots => {
    target.id: DraftSnapshot(
      text: '',
      messageQuotes: [
        _quote(
          const MessageOrigin(
            'reply',
            'v1',
            ownerId: 'source',
            knowledgeId: _id,
          ),
        ),
      ],
    ),
  };

  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (sessions: [target, source], activeId: target.id);

  @override
  Future<void> saveSessions(
    List<ChatSession> sessions,
    String activeId,
  ) async {}
}
