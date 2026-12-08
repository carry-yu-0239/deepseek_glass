import 'package:deepseek_glass/api/deepseek_client.dart';
import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Sessions extends LocalStore {
  var data = [ChatSession(id: 'configured', name: '课业').toJson()];
  String active = 'configured';

  @override
  Future<String?> readApiKey() async => 'fixture';

  @override
  Future<({String? activeId, List<ChatSession> sessions})>
  readSessions() async =>
      (activeId: active, sessions: data.map(ChatSession.fromJson).toList());

  @override
  Future<void> saveSessions(List<ChatSession> sessions, String activeId) async {
    data = sessions.map((session) => session.toJson()).toList();
    active = activeId;
  }
}

class _Transport extends DeepSeekClient {
  _Transport(this.seen);
  final List<GenerationSettings> seen;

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
    seen.add(settings);
    yield '回答';
    onStop?.call('end_turn');
    onComplete?.call([
      {'type': 'text', 'text': '回答'},
    ]);
  }
}

void main() {
  testWidgets(
    'opt-in send buffer restores the draft and never calls the API before release',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final store = _Sessions();
      store.data.first['overrides'] = {'undoSend': true};
      final seen = <GenerationSettings>[];
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: store,
          clientFactory: () => _Transport(seen),
        ),
      );
      await tester.pumpAndSettle();
      final input = find.byKey(const ValueKey('composer-input'));
      final send = find.byKey(const ValueKey('send-stop'));
      final undo = find.byKey(const ValueKey('undo-send'));
      await tester.enterText(input, '原样保留的草稿');
      await tester.tap(send);
      await tester.pump(const Duration(milliseconds: 200));
      expect(undo, findsOneWidget);
      expect(seen, isEmpty);
      await tester.tap(undo);
      await tester.pumpAndSettle();
      expect(undo, findsNothing);
      expect(seen, isEmpty);
      expect(find.text('原样保留的草稿'), findsOneWidget);
      await tester.tap(send);
      await tester.pump(const Duration(milliseconds: 2500));
      expect(seen, isEmpty);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(seen, hasLength(1));
      expect(undo, findsNothing);
    },
  );

  testWidgets(
    'conversation controls affect only the selected chat and survive reopen',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final store = _Sessions();
      final seen = <GenerationSettings>[];
      Future<void> open() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        await tester.pumpWidget(
          buildGlassSeekApp(
            liquidGlass: null,
            store: store,
            clientFactory: () => _Transport(seen),
          ),
        );
        await tester.pumpAndSettle();
      }

      Future<void> touch(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      Future<void> choose(String field, String option) => touch(
        find.descendant(
          of: find.byKey(ValueKey('conversation-setting-$field')),
          matching: find.text(option),
        ),
      );
      Future<void> ask(String text) async {
        await tester.enterText(
          find.byKey(const ValueKey('composer-input')),
          text,
        );
        await tester.tap(find.byKey(const ValueKey('send-stop')));
        await tester.pumpAndSettle();
      }

      await open();
      await touch(find.byKey(const ValueKey('conversation-settings')));
      expect(find.text('对话配置'), findsOneWidget);
      await choose('model', 'Pro');
      final effort = find.byKey(const ValueKey('conversation-effort-slider'));
      await tester.ensureVisible(effort);
      await tester.tapAt(
        tester.getTopRight(effort) +
            Offset(-10, tester.getSize(effort).height / 2),
      );
      await tester.pumpAndSettle();
      await choose('search', '关闭');
      await touch(find.byKey(const ValueKey('conversation-settings-apply')));
      expect(find.textContaining('Pro · 最高推理'), findsOneWidget);
      await ask('当前会话怎么配置？');
      expect(seen.single.model, 'deepseek-v4-pro');
      expect(seen.single.effort, 'max');
      expect(seen.single.search, isFalse);

      await touch(find.byKey(const ValueKey('new-chat')));
      await ask('新会话用什么？');
      expect(seen.last.model, 'deepseek-flash');
      expect(seen.last.effort, 'high');
      expect(seen.last.search, isTrue);

      store.active = 'configured';
      await open();
      expect(find.textContaining('Pro · 最高推理'), findsOneWidget);
      await ask('重开以后还生效吗？');
      expect(seen.last.model, 'deepseek-v4-pro');
      expect(seen.last.search, isFalse);
      expect(
        store.data.firstWhere(
          (item) => item['id'] == 'configured',
        )['overrides'],
        {'model': 'deepseek-v4-pro', 'effort': 'max', 'search': false},
      );
    },
  );
}
