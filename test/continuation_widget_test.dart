import 'dart:convert';
import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _MemoryStore extends LocalStore {
  List<ChatSession> saved = [];
  MessageStatus? rawStatus;
  int savedFinished = 0;
  @override
  Future<String?> readApiKey() async => 'sk-fake';
  @override
  Future<GenerationSettings> readGenerationSettings() async =>
      const GenerationSettings();
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (sessions: <ChatSession>[], activeId: null);
  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) async {
    rawStatus = sessions.first.messages.last.status;
    if (rawStatus == MessageStatus.interrupted ||
        rawStatus == MessageStatus.completed) {
      savedFinished++;
    }
    saved = sessions.map((s) => ChatSession.fromJson(s.toJson())).toList();
  }
}

void main() {
  testWidgets('a capped code reply keeps its text and resumes in place', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final storage = _MemoryStore();
    var calls = 0;
    const firstPart = '第一段。\n\n```html\n<div>';
    const after = '长回复</div>\n```';
    DeepSeekClient makeClient() => DeepSeekClient(
      client: MockClient((request) async {
        final body = jsonDecode(request.body) as Map;
        expect(body, isNot(contains('max_tokens')));
        final first = calls++ == 0;
        final messages = body['messages'] as List;
        if (!first) expect(messages.last['content'].last['text'], firstPart);
        final frames = [
          {
            'type': 'content_block_start',
            'index': 0,
            'content_block': {
              'type': 'text',
              'text': first ? firstPart : after,
            },
          },
          {
            'type': 'message_delta',
            'delta': {'stop_reason': first ? 'max_tokens' : 'end_turn'},
          },
          {'type': 'message_stop'},
        ];
        return http.Response.bytes(
          utf8.encode(
            frames.map((frame) => 'data: ${jsonEncode(frame)}\n\n').join(),
          ),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      }),
    );
    await tester.pumpWidget(
      buildGlassSeekApp(
        liquidGlass: null,
        clientFactory: makeClient,
        store: storage,
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('composer-input')),
      '写完整的 HTML',
    );
    Future<void> settleAfter(int savedCount) async {
      for (var i = 0; i < 20 && storage.savedFinished < savedCount; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
      expect(
        storage.savedFinished,
        savedCount,
        reason:
            'API calls: $calls, last status: ${storage.rawStatus}, '
            'display: ${tester.widgetList<Text>(find.byType(Text)).map((w) => w.data).toList()}',
      );
    }

    await tester.tap(find.byKey(const ValueKey('send-stop')));
    await settleAfter(1);
    expect(storage.saved.single.messages.last.stopReason, 'max_tokens');
    expect(find.text('已达输出上限'), findsOneWidget);
    expect(find.byKey(const ValueKey('chat-error')), findsNothing);
    expect(find.text('继续生成'), findsOneWidget);
    await tester.ensureVisible(find.text('继续生成'));
    await tester.tap(find.text('继续生成'));
    await settleAfter(2);
    expect(calls, 2);
    expect(find.text('继续生成'), findsNothing);
    expect(storage.saved.single.messages, hasLength(2));
    expect(storage.saved.single.messages.last.content, firstPart + after);
    expect(find.text('复制代码'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
