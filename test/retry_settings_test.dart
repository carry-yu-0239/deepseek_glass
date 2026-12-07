import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/ui/glass_controls.dart';
import 'package:deepseek_glass/ui/message_bubble.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final useOriginal in [false, true]) {
    testWidgets(
      'retry selects ${useOriginal ? 'the original' : 'current'} settings without mixing limits',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        FlutterSecureStorage.setMockInitialValues({});
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(430, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final store = _History();
        final captured = <GenerationSettings>[];
        await tester.pumpWidget(
          buildGlassSeekApp(
            liquidGlass: null,
            store: store,
            clientFactory: () => _Client(captured),
          ),
        );
        await tester.pumpAndSettle();
        if (useOriginal) {
          final options = tester
              .widgetList<GlassActionMenu>(find.byType(GlassActionMenu))
              .singleWhere((menu) => menu.tooltip == '重试选项');
          options.items
              .singleWhere((item) => item.label == '按原参数重试')
              .onPressed!();
        } else {
          final bubble = tester
              .widgetList<MessageBubble>(find.byType(MessageBubble))
              .singleWhere((bubble) => !bubble.message.isUser);
          bubble.onRetry!();
        }
        await tester.pumpAndSettle();
        final settings = captured.single;
        expect(
          settings.model,
          useOriginal ? 'deepseek-v4-pro' : 'deepseek-flash',
        );
        expect(settings.maxTokens, useOriginal ? 111 : 444);
        expect(settings.thinking, !useOriginal);
        expect(settings.search, !useOriginal);
        expect(
          store.chat.messages.last.generation?.toJson(),
          settings.toJson(),
        );
      },
    );
  }

  testWidgets(
    'a migrated general chat does not offer former project instructions',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(430, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = _History();
      final previous = store.chat.messages.last;
      store.chat.messages[1] = ChatMessage.fromJson({
        ...previous.toJson(),
        'generationScope': {'projectId': 'deleted-project'},
        'generation': {...previous.generation!.toJson(), 'system': '旧项目专有提示词'},
      });
      final captured = <GenerationSettings>[];
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: store,
          clientFactory: () => _Client(captured),
        ),
      );
      await tester.pumpAndSettle();
      final bubble = tester
          .widgetList<MessageBubble>(find.byType(MessageBubble))
          .singleWhere((bubble) => !bubble.message.isUser);
      expect(bubble.onRetryOriginal, isNull);
      bubble.onRetry!();
      await tester.pumpAndSettle();
      expect(captured.single.system, isEmpty);
      expect(captured.single.model, 'deepseek-flash');
    },
  );
}

class _History extends LocalStore {
  ChatSession chat = ChatSession(
    id: 'config',
    messages: [
      ChatMessage(role: 'user', content: '重试这条'),
      ChatMessage(
        role: 'assistant',
        content: '旧回复',
        status: MessageStatus.interrupted,
        stopReason: 'stopped',
        generation: const GenerationSettings(
          model: 'deepseek-v4-pro',
          maxTokens: 111,
          thinking: false,
          search: false,
        ),
      ),
    ],
  );
  @override
  Future<String?> readApiKey() async => 'fixture';
  @override
  Future<GenerationSettings> readGenerationSettings() async =>
      const GenerationSettings(maxTokens: 444);
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async =>
      (sessions: [ChatSession.fromJson(chat.toJson())], activeId: chat.id);
  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) async {
    chat = ChatSession.fromJson(sessions.single.toJson());
  }
}

class _Client extends DeepSeekClient {
  _Client(this.captured);
  final List<GenerationSettings> captured;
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
  }) async* {
    captured.add(settings);
    yield '新回复';
    onStop?.call('end_turn');
  }
}
