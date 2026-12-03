import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  testWidgets('draft survives quick prompts and cold restoration', (
    tester,
  ) async {
    final store = LocalStore();
    await tester.pumpWidget(buildGlassSeekApp(liquidGlass: null, store: store));
    await tester.pumpAndSettle();
    final input = find.byKey(const ValueKey('composer-input'));
    await tester.enterText(input, '保留前文');
    await tester.tap(find.text('帮我分析代码'));
    await tester.pump(const Duration(milliseconds: 650));
    await tester.pumpAndSettle();
    final merged = tester.widget<prism.TextField>(input).controller!.text;
    expect(merged, contains('保留前文'));
    expect(merged, contains('帮我分析下面的代码'));
    await tester.runAsync(() async {
      // The encrypted writes may be scheduled off the widget test clock.
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(buildGlassSeekApp(liquidGlass: null));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(tester.widget<prism.TextField>(input).controller!.text, merged);
  });

  testWidgets(
    'reading position is kept across chats and return arrow follows latest',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1050, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final chat = ChatSession(
        id: 'long-one',
        name: '长会话',
        messages: List.generate(
          32,
          (i) => ChatMessage(role: 'user', content: '消息 $i ：${'阅读测试。' * 28}'),
        ),
      );
      final other = ChatSession(
        id: 'other',
        name: '第二条会话',
        messages: [ChatMessage(role: 'user', content: '稍后回去继续读。')],
      );
      await tester.pumpWidget(
        buildGlassSeekApp(
          liquidGlass: null,
          store: _FixtureStore([chat, other]),
        ),
      );
      await tester.pumpAndSettle();
      final list = find.byKey(const ValueKey(('chat-scroll', 'long-one')));
      final latest = find.byKey(const ValueKey('jump-to-latest'));
      ScrollController controller() =>
          tester.widget<ListView>(list).controller!;
      expect(controller().position.extentAfter, lessThan(1));
      await tester.drag(list, const Offset(0, 240));
      await tester.pumpAndSettle();
      expect(latest, findsOneWidget);
      final oldOffset = controller().offset;
      expect(controller().position.extentAfter, greaterThan(100));
      final pane = find.byKey(const ValueKey('tablet-history-pane'));
      await tester.tap(find.descendant(of: pane, matching: find.text('第二条会话')));
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: pane, matching: find.text('长会话')));
      await tester.pumpAndSettle();
      expect(controller().offset, closeTo(oldOffset, 2));
      expect(latest, findsOneWidget);
      await tester.tap(latest);
      await tester.pumpAndSettle();
      expect(controller().position.extentAfter, lessThan(1));
      expect(latest, findsNothing);
    },
  );
}

class _FixtureStore extends LocalStore {
  _FixtureStore(this.sessions);
  final List<ChatSession> sessions;
  @override
  Future<String?> readApiKey() async => null;
  @override
  Future<({List<ChatSession> sessions, String? activeId})>
  readSessions() async => (sessions: sessions, activeId: sessions.first.id);

  @override
  Future<void> saveSessions(
    List<ChatSession> sessions,
    String activeId,
  ) async {}
}
