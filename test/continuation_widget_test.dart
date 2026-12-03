import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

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

// Pin protocol behavior in deepseek_client_test.dart, and exercise the real
// conversation widgets with completed stream events, independent of HTTP's
// fake-clock cancellation behavior.
class _FixtureClient extends DeepSeekClient {
  _FixtureClient(this.text, this.reason, this.expectedPrefix);
  final String text, reason;
  final String? expectedPrefix;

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
    expect(prefix?.content, expectedPrefix);
    final blocks = <Map<String, dynamic>>[
      {'type': 'text', 'text': text},
    ];
    onProgress?.call(blocks);
    onStop?.call(reason);
    onComplete?.call(blocks);
    return Stream.value(text);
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
    DeepSeekClient makeClient() {
      final first = calls++ == 0;
      return _FixtureClient(
        first ? firstPart : after,
        first ? 'max_tokens' : 'end_turn',
        first ? null : firstPart,
      );
    }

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
