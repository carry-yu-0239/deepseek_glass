import 'dart:async';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

class _ParallelStore extends LocalStore {
  List<ChatSession> saved = [];
  @override
  Future<String?> readApiKey() async => 'sk-fixture';
  @override
  Future<GenerationSettings> readGenerationSettings() async =>
      const GenerationSettings();
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (sessions: <ChatSession>[], activeId: null);
  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) async {
    saved = sessions.map((s) => ChatSession.fromJson(s.toJson())).toList();
  }
}

class _ControlledClient extends DeepSeekClient {
  final response = StreamController<String>();
  String? question;
  void Function(String?)? _stop;
  void Function(List<Map<String, dynamic>>)? _complete;

  @override
  Stream<String> streamReply({
    required String apiKey,
    required List<ChatMessage> history,
    required bool thinking,
    required bool webSearch,
    GenerationSettings settings = const GenerationSettings(),
    ChatMessage? prefix,
    Future<void>? abortTrigger,
    void Function(List<Map<String, dynamic>> blocks)? onComplete,
    void Function(List<Map<String, dynamic>> blocks)? onProgress,
    void Function(String? reason)? onStop,
  }) {
    question = history.last.content;
    _stop = onStop;
    _complete = onComplete;
    return response.stream;
  }

  void finish(String text) {
    response.add(text);
    _stop?.call('end_turn');
    _complete?.call([
      {'type': 'text', 'text': text},
    ]);
    unawaited(response.close());
  }
}

void main() {
  testWidgets(
    'three conversations stream independently and store replies in the correct session',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1040, 840);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _ParallelStore();
      final clients = <_ControlledClient>[];
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: store,
          clientFactory: () {
            final client = _ControlledClient();
            clients.add(client);
            return client;
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('tablet-history-pane')), findsOneWidget);
      final composer = find.byKey(const ValueKey('composer-input'));
      Future<void> pumpFrames() async {
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 65));
        }
      }

      await tester.enterText(composer, '第一段提问');
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      await pumpFrames();
      expect(clients.single.question, '第一段提问');
      await tester.tap(find.byKey(const ValueKey('new-chat')));
      await pumpFrames();
      await tester.enterText(composer, '第二段提问');
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      await pumpFrames();
      expect(clients.map((client) => client.question), ['第一段提问', '第二段提问']);
      await tester.tap(find.byKey(const ValueKey('new-chat')));
      await pumpFrames();
      await tester.enterText(composer, '第三段提问');
      await tester.tap(find.byKey(const ValueKey('send-stop')));
      await pumpFrames();
      expect(clients[2].question, '第三段提问');
      clients[2].finish('第三个独立回复');
      clients[1].finish('第二个独立回复');
      await pumpFrames();
      clients[0].finish('第一个独立回复');
      await tester.pumpAndSettle();
      final byQuestion = {
        for (final session in store.saved)
          session.messages.first.content: session.messages.last.content,
      };
      expect(byQuestion['第一段提问'], '第一个独立回复');
      expect(byQuestion['第二段提问'], '第二个独立回复');
      expect(byQuestion['第三段提问'], '第三个独立回复');
      expect(tester.takeException(), isNull);
    },
  );
}
