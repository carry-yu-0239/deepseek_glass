import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/ui/composer_send_control.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:shared_preferences/shared_preferences.dart';

class _ModeStore extends LocalStore {
  final session = ChatSession(id: 'mode-fixture');
  @override
  Future<String?> readApiKey() async => 'sk-testing';
  @override
  Future<GenerationSettings> readGenerationSettings() async =>
      const GenerationSettings(thinking: false, search: false, readLinks: true);
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (sessions: [session], activeId: session.id);
  @override
  Future<void> saveSessions(
    List<ChatSession> sessions,
    String activeId,
  ) async {}
}

class _ModeClient extends DeepSeekClient {
  _ModeClient(this.calls);
  final List<(bool, bool, bool)> calls;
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
    calls.add((thinking, webSearch, settings.readLinks));
    onStop?.call('end_turn');
    onComplete?.call([
      {'type': 'text', 'text': '已回复'},
    ]);
    return Stream.value('已回复');
  }
}

void main() {
  void phone(WidgetTester tester) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets(
    'visible mode chooser uses the same send paths and first-use hint is not repeated',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      phone(tester);
      final calls = <(bool, bool, bool)>[];
      final store = _ModeStore();
      Future<void> open() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await tester.pumpWidget(
          buildGlassSeekApp(
            liquidGlass: null,
            store: store,
            clientFactory: () => _ModeClient(calls),
          ),
        );
        await tester.pumpAndSettle();
      }

      await open();
      final composer = find.byKey(const ValueKey('composer-input'));
      final shortcut = find.byKey(const ValueKey('compose-mode-shortcut'));
      final hint = find.byKey(const ValueKey('send-mode-hint'));
      await tester.enterText(composer, '只走联网');
      await tester.pumpAndSettle();
      expect(hint, findsOneWidget);
      expect(shortcut, findsOneWidget);
      await tester.tap(shortcut);
      await tester.pumpAndSettle();
      expect(hint, findsNothing);
      await tester.tap(find.text('仅联网'));
      await tester.pumpAndSettle();
      expect(calls, [(false, true, true)]);
      expect(await store.readSendModeHintSeen(), isTrue);
      await open();
      await tester.enterText(composer, '再次输入');
      await tester.pumpAndSettle();
      expect(shortcut, findsOneWidget);
      expect(hint, findsNothing);
    },
  );

  testWidgets(
    'composer applies each per-message mode and makes plain tap reasoning plus online',
    (tester) async {
      phone(tester);
      final calls = <(bool, bool, bool)>[];
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: _ModeStore(),
          clientFactory: () => _ModeClient(calls),
        ),
      );
      await tester.pumpAndSettle();
      final composer = find.byKey(const ValueKey('composer-input'));
      final send = find.byType(ComposerSendControl);
      await tester.enterText(composer, '默认模式');
      await tester.pumpAndSettle();
      await tester.tap(send);
      await tester.pumpAndSettle();
      for (final (mode, text) in [
        (ComposerSendMode.reasoningOnly, 'https://example.com/只推理'),
        (ComposerSendMode.webOnly, '仅联网'),
        (ComposerSendMode.economy, 'https://example.com/节省'),
      ]) {
        await tester.enterText(composer, text);
        await tester.pump();
        tester.widget<ComposerSendControl>(send).onSend(mode);
        await tester.pumpAndSettle();
      }
      expect(calls, [
        (true, true, true),
        (true, false, false),
        (false, true, true),
        (false, false, false),
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'history is left, chat defaults to middle, settings is right and inline',
    (tester) async {
      phone(tester);
      await tester.pumpWidget(
        buildGlassSeekApp(liquidGlass: null, store: _ModeStore()),
      );
      await tester.pumpAndSettle();
      final dock = find.byType(prism.NavigationDock);
      final widget = tester.widget<prism.NavigationDock>(dock);
      expect(widget.destinations.map((e) => e.label), ['历史', '对话', '设置']);
      expect(widget.selectedIndex, 1);
      final settings = find
          .descendant(of: dock, matching: find.text('设置'))
          .first;
      await tester.tap(settings);
      await tester.pumpAndSettle();
      expect(tester.widget<prism.NavigationDock>(dock).selectedIndex, 2);
      expect(find.byKey(const ValueKey('api-key')), findsOneWidget);
      expect(find.byKey(const ValueKey('composer-input')), findsNothing);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(tester.widget<prism.NavigationDock>(dock).selectedIndex, 1);
      expect(find.byKey(const ValueKey('composer-input')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'empty composer starts voice by tap or input hold, never sends a request',
    (tester) async {
      phone(tester);
      const channel = MethodChannel('glassseek/android');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final events = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'startRecording' || call.method == 'finishRecording')
          events.add(call.method);
        if (call.method == 'takeIncoming') return <Object?>[];
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final calls = <(bool, bool, bool)>[];
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: _ModeStore(),
          clientFactory: () => _ModeClient(calls),
        ),
      );
      await tester.pumpAndSettle();
      final send = find.byType(ComposerSendControl);
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(events, ['startRecording']);
      await tester.tap(send);
      await tester.pumpAndSettle();
      expect(events.last, 'finishRecording');
      final field = find.byKey(const ValueKey('composer-input'));
      final gesture = await tester.startGesture(tester.getCenter(field));
      await tester.pump(const Duration(milliseconds: 610));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(events, ['startRecording', 'finishRecording', 'startRecording']);
      expect(calls, isEmpty);
      await tester.tap(send);
      await tester.pumpAndSettle();
    },
  );
}
