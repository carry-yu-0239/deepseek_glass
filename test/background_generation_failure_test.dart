import 'dart:async';

import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/models/reply_failure.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final (kind, error, expected) in [
    (
      ReplyFailureKind.timeout,
      TimeoutException('raw fixture token sk-should-not-appear'),
      '响应超时，请重试',
    ),
    (
      ReplyFailureKind.authentication,
      const DeepSeekFailure(
        'raw fixture token sk-should-not-appear',
        statusCode: 401,
      ),
      '验证失败，请检查 API Key',
    ),
    (
      ReplyFailureKind.attachment,
      const DeepSeekFailure(
        'raw fixture token sk-should-not-appear',
        kind: ReplyFailureKind.attachment,
      ),
      '当前模型不支持这类附件',
    ),
  ]) {
    testWidgets(
      'background ${kind.name} belongs to its own reply after restart',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        FlutterSecureStorage.setMockInitialValues({});
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1100, 850);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final history = _History();
        final provider = _HeldClient();
        Widget app() => buildGlassSeekApp(
          liquidGlass: null,
          store: history,
          clientFactory: () => provider,
        );
        await tester.pumpWidget(app());
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const ValueKey('composer-input')),
          '第一条要回答',
        );
        await tester.tap(find.byKey(const ValueKey('send-stop')));
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(provider.started, isTrue);
        await tester.tap(find.byKey(const ValueKey(('history-row', 'b'))));
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 40));
        }
        expect(history.activeId, 'b');
        provider.finish.completeError(error);
        await tester.pumpAndSettle();
        expect(find.text(expected), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpWidget(app());
        await tester.pumpAndSettle();
        expect(find.text(expected), findsNothing);
        await tester.tap(find.byKey(const ValueKey(('history-row', 'a'))));
        await tester.pumpAndSettle();
        expect(find.text(expected), findsOneWidget);
        expect(find.textContaining('sk-should-not-appear'), findsNothing);
        final failure = history.records
            .firstWhere((session) => session.id == 'a')
            .messages
            .last
            .failure!;
        expect(failure.kind, kind);
        expect(failure.toJson()['retryable'], kind == ReplyFailureKind.timeout);
      },
    );
  }
}

class _History extends LocalStore {
  var records = [
    ChatSession(id: 'a', name: '甲对话'),
    ChatSession(id: 'b', name: '乙对话'),
  ];
  String activeId = 'a';

  @override
  Future<String?> readApiKey() async => 'fake';
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (
    sessions: [for (final item in records) ChatSession.fromJson(item.toJson())],
    activeId: activeId,
  );
  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) async {
    records = [
      for (final item in sessions) ChatSession.fromJson(item.toJson()),
    ];
    this.activeId = activeId;
  }
}

class _HeldClient extends DeepSeekClient {
  final finish = Completer<void>();
  bool started = false;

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
    started = true;
    await finish.future;
  }
}
