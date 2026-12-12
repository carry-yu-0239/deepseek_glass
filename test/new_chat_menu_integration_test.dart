import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/classroom.dart';
import 'package:deepseek_glass/models/draft_snapshot.dart';
import 'package:deepseek_glass/models/generation_overrides.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/ui/glass_controls.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _newChat = find.byKey(const ValueKey('new-chat'));
final _composer = find.byKey(const ValueKey('composer-input'));
Finder _historyRow(String id) => find.byKey(ValueKey(('history-row', id)));

void _viewport(WidgetTester tester, Size size) {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _open(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pumpAndSettle();
  await tester.pumpWidget(buildGlassSeekApp(liquidGlass: null));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'rapid New reuses one workspace scratch across history and restart',
    (tester) async {
      _viewport(tester, const Size(1200, 950));
      final original = [
        ChatSession(id: 'used', name: '已有对话'),
        ChatSession(id: 'scratch'),
        ChatSession(id: 'older-unused'),
        ChatSession(id: 'draft'),
        ChatSession(id: 'pending-reference'),
        ChatSession(
          id: 'configured',
          overrides: const GenerationOverrides(search: false),
        ),
        ChatSession(
          id: 'classroom',
          classroomBinding: const ClassroomBinding.live('classroom'),
          hasClassroomRecord: true,
        ),
        ChatSession(
          id: 'untouched-other-project',
          projectId: 'another-workspace',
        ),
      ];
      final seed = LocalStore()
        ..draftSnapshots = {
          'draft': DraftSnapshot(text: '不能覆盖的草稿'),
          'pending-reference': DraftSnapshot(references: ['missing-file']),
        };
      await seed.saveSessions(original, 'used');

      await _open(tester);
      expect(_historyRow('used'), findsOneWidget);
      expect(_historyRow('scratch'), findsNothing);
      expect(_historyRow('older-unused'), findsNothing);
      expect(_historyRow('draft'), findsOneWidget);
      expect(_historyRow('pending-reference'), findsOneWidget);
      expect(_historyRow('configured'), findsOneWidget);
      expect(_historyRow('classroom'), findsOneWidget);
      for (var i = 0; i < 4; i++) {
        await tester.tap(_newChat);
      }
      await tester.pumpAndSettle();
      expect(_historyRow('scratch'), findsOneWidget);
      expect(_historyRow('older-unused'), findsNothing);

      await tester.tap(_historyRow('draft'));
      await tester.pumpAndSettle();
      expect(find.text('不能覆盖的草稿'), findsOneWidget);
      expect(_historyRow('scratch'), findsNothing);
      await tester.tap(_newChat);
      await tester.pumpAndSettle();
      expect(find.text('不能覆盖的草稿'), findsNothing);
      expect(_historyRow('scratch'), findsOneWidget);

      await _open(tester);
      expect(_historyRow('scratch'), findsOneWidget);
      expect(_historyRow('older-unused'), findsNothing);
      await tester.tap(_historyRow('used'));
      await tester.pumpAndSettle();
      await tester.tap(_newChat);
      await tester.pumpAndSettle();
      final reader = LocalStore();
      final result = await reader.readSessions();
      expect(result.activeId, 'scratch');
      expect(
        result.sessions.map((s) => s.id).toSet(),
        original.map((s) => s.id).toSet(),
      );
      expect(reader.draftSnapshots['draft']?.text, '不能覆盖的草稿');
      expect(reader.draftSnapshots['pending-reference']?.references, [
        'missing-file',
      ]);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('first New creates only one in the current workspace', (
    tester,
  ) async {
    _viewport(tester, const Size(1200, 900));
    await LocalStore().saveSessions([
      ChatSession(id: 'saved', name: '保留当前对话'),
      ChatSession(id: 'other-scratch', projectId: 'another-project'),
    ], 'saved');
    await _open(tester);
    for (var i = 0; i < 5; i++) {
      await tester.tap(_newChat);
    }
    await tester.pumpAndSettle();
    final reader = LocalStore();
    final saved = await reader.readSessions();
    expect(saved.sessions, hasLength(3));
    final fresh = saved.sessions.singleWhere((s) => s.id == saved.activeId);
    expect(fresh.id, isNot(anyOf('saved', 'other-scratch')));
    expect(fresh.projectId, isNull);
    expect(fresh.messages, isEmpty);
    expect(_historyRow(fresh.id), findsOneWidget);
    expect(_historyRow('other-scratch'), findsNothing);
  });

  testWidgets(
    'New on phone history reopens the scratch, rather than doing nothing',
    (tester) async {
      _viewport(tester, const Size(390, 844));
      await _open(tester);
      expect(_composer, findsOneWidget);
      await tester.tap(find.text('历史'));
      await tester.pumpAndSettle();
      expect(find.text('搜索全部课堂、笔记和对话'), findsOneWidget);
      await tester.tap(_newChat);
      await tester.pumpAndSettle();
      expect(_composer, findsOneWidget);
      expect(find.text('搜索全部课堂、笔记和对话'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('conversation overflow uses purpose-specific Prism glyphs', (
    tester,
  ) async {
    _viewport(tester, const Size(1000, 790));
    await LocalStore().saveSessions([
      ChatSession(
        id: 'conversation',
        messages: [ChatMessage(role: 'user', content: '示例提问')],
      ),
    ], 'conversation');
    await _open(tester);
    final trigger = find.byKey(const ValueKey('chat-more'));
    final menu = tester.widget<GlassActionMenu>(
      find.ancestor(of: trigger, matching: find.byType(GlassActionMenu)),
    );
    final symbols = {for (final item in menu.items) item.label: item.glyph};
    expect(symbols.values, everyElement(isNotNull));
    expect(symbols.values.toSet().length, symbols.length);
    expect(symbols['在对话中搜索'], same(Glyphs.search));
    expect(symbols['打开定位链接'], isNot(same(symbols['专注阅读'])));
    expect(symbols['专注阅读'], isNot(same(symbols['将对话转为课堂'])));
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(find.text('打开定位链接'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
