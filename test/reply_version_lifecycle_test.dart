import 'dart:convert';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/ui/message_bubble.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('cold restore can continue a plain-text partial response', () {
    final interrupted = ChatMessage.fromJson({
      'role': 'assistant',
      'content': '收到的部分正文',
      'status': 'streaming',
      'blocks': [
        {'type': 'text', 'text': '收到的部分正文'},
      ],
    });
    expect(interrupted.status, MessageStatus.interrupted);
    expect(interrupted.canContinue, isTrue);
    final unsafe = ChatMessage.fromJson({
      'role': 'assistant',
      'content': '收到的部分正文',
      'status': 'streaming',
      'blocks': [
        {'type': 'tool_use', 'name': 'example'},
        {'type': 'text', 'text': '收到的部分正文'},
      ],
    });
    expect(unsafe.canContinue, isFalse);
  });

  test('old conversations get the same logical IDs on repeated restores', () {
    final legacy = {
      'id': 'legacy-chat',
      'messages': [
        {'role': 'user', 'content': '问题'},
        {'role': 'assistant', 'content': '回复'},
      ],
    };
    final first = ChatSession.fromJson(legacy);
    final second = ChatSession.fromJson(legacy);
    expect(first.messages.map((x) => x.id), second.messages.map((x) => x.id));
    expect(first.messages[0].id, isNot(first.messages[1].id));
  });

  testWidgets('failed retry preserves its previous partial reply', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(430, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final history = _History();
    final original = history.chat.messages.last;
    Widget app() => buildGlassSeekApp(
      liquidGlass: null,
      store: history,
      clientFactory: _FailedClient.new,
    );
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    final retry = tester
        .widgetList<MessageBubble>(find.byType(MessageBubble))
        .singleWhere((bubble) => !bubble.message.isUser)
        .onRetry!;
    retry();
    await tester.pumpAndSettle();
    expect(history.chat.messages.last.status, MessageStatus.failed);
    expect(jsonEncode(history.chat.toJson()), contains('首次回复保留'));
    expect(history.chat.messages.last.id, original.id);
    expect(history.chat.messages.last.versionId, isNot(original.versionId));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    await tester.tap(find.text('版本 2/2'));
    await tester.pumpAndSettle();
    expect(find.text('首次回复保留', findRichText: true), findsOneWidget);
    expect(history.chat.messages.last.status, MessageStatus.failed);
    await tester.tap(find.text('使用此版本'));
    await tester.pumpAndSettle();
    expect(history.chat.messages.last.content, '首次回复保留');
    expect(history.chat.messages.last.versionId, original.versionId);
    expect(
      history.chat.messages.last.previousReplies.single.restore().status,
      MessageStatus.failed,
    );
  });
}

class _History extends LocalStore {
  ChatSession chat = ChatSession(
    id: 'replies',
    messages: [
      ChatMessage(role: 'user', content: '问题'),
      ChatMessage(
        role: 'assistant',
        content: '首次回复保留',
        status: MessageStatus.interrupted,
        stopReason: 'stopped',
      ),
    ],
  );
  @override
  Future<String?> readApiKey() async => 'fake';
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async =>
      (sessions: [ChatSession.fromJson(chat.toJson())], activeId: chat.id);
  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) async {
    chat = ChatSession.fromJson(sessions.single.toJson());
  }
}

class _FailedClient extends DeepSeekClient {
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
    throw StateError('fixture network failure');
  }
}
