import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/screens/history_sheet.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

ChatSession _chat(
  String id,
  String title,
  String body,
  DateTime date, {
  bool pinned = false,
  bool favorite = false,
  bool archived = false,
}) => ChatSession(
  id: id,
  name: title,
  pinned: pinned,
  favorite: favorite,
  archived: archived,
  messages: [ChatMessage(role: 'user', content: body, createdAt: date)],
);

void main() {
  test('history reuses a normalized query and invalidates after mutations', () {
    final now = DateTime(2026, 12, 3, 19, 52);
    final alpha = _chat('one', '标题甲', 'Program ALPHA', now);
    final beta = _chat('two', '标题乙', 'DataBeta', now);
    final sessions = [alpha, beta];
    final index = HistoryIndex()..update(sessions);
    final cached = index.matches(HistoryFilter.chats, ' Alpha ');
    expect(cached, [alpha]);
    expect(
      identical(cached, index.matches(HistoryFilter.chats, 'ALPHA')),
      isTrue,
    );
    index.update(sessions);
    expect(
      identical(cached, index.matches(HistoryFilter.chats, 'alpha')),
      isTrue,
    );
    alpha.messages.last.content = 'Brand new Gamma';
    index.update(sessions);
    expect(index.matches(HistoryFilter.chats, 'alpha'), isEmpty);
    expect(index.matches(HistoryFilter.chats, 'gamma'), [alpha]);
    beta.favorite = true;
    beta.archived = true;
    index.update(sessions);
    expect(index.matches(HistoryFilter.favorites, ''), isEmpty);
    expect(index.matches(HistoryFilter.archive, 'DataBeta'), [beta]);
    beta.archived = false;
    index.update(sessions);
    expect(index.matches(HistoryFilter.favorites, 'DATA'), [beta]);
  });

  test(
    'history sections preserve archives and pin priority; preview skips empty replies',
    () {
      final now = DateTime(2026, 12, 3, 18, 0);
      final today = _chat('today', '今日问题', '最近的内容', DateTime(2026, 12, 3));
      final yesterday = _chat(
        'yesterday',
        '昨日问题',
        '第一行\n第二行',
        DateTime(2026, 12, 2),
      );
      final pinned = _chat('pin', '值得保留', '置顶内容', DateTime(2025), pinned: true);
      final recent = _chat('recent', '近期问题', '近期内容', DateTime(2026, 11, 30));
      final earlier = _chat('earlier', '更早的问题', '更早内容', DateTime(2026, 11, 26));
      final index = HistoryIndex()
        ..update([yesterday, earlier, today, recent, pinned]);
      final sections = index.sections(HistoryFilter.chats, '', now);
      expect(sections.map((s) => s.group), HistoryDateGroup.values);
      expect(sections.map((s) => s.chats.single), [
        pinned,
        today,
        yesterday,
        recent,
        earlier,
      ]);
      yesterday.messages.add(
        ChatMessage(role: 'assistant', content: '', createdAt: now),
      );
      expect(index.preview(yesterday), '第一行 第二行');
      yesterday.messages.last.content = '流式回复';
      expect(index.preview(yesterday), '流式回复');
    },
  );

  testWidgets(
    'history renders contextual rows and waits for the latest search',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 780);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final today = DateTime.now();
      final a = _chat('a', '方案一', '第一份资料', today);
      final b = _chat('b', '方案二', '第二份资料 DataBeta', today, pinned: true);
      ChatSession? selected;
      await tester.pumpWidget(
        prism.PrismApp(
          localizationsDelegates: const [GlassLocalizationsDelegate()],
          home: prism.PrismScaffold(
            bar: const PreferredSize(
              preferredSize: Size.zero,
              child: SizedBox.shrink(),
            ),
            body: HistorySheet(
              inline: true,
              sessions: [a, b],
              active: a,
              onSelect: (value) => selected = value,
              rename: (_) async {},
              remove: (_) async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('置顶'), findsOneWidget);
      expect(find.text('今天'), findsOneWidget);
      expect(find.text('第二份资料 DataBeta'), findsOneWidget);
      expect(find.byKey(const ValueKey('chat-options-b')), findsOneWidget);
      final field = find.byType(EditableText);
      await tester.enterText(field, '第一');
      await tester.pump(const Duration(milliseconds: 110));
      expect(find.text('方案二'), findsOneWidget);
      await tester.enterText(field, 'databeta');
      await tester.pump(const Duration(milliseconds: 160));
      expect(find.text('方案一'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('方案一'), findsNothing);
      expect(find.text('方案二'), findsOneWidget);
      await tester.tap(find.text('方案二'));
      await tester.pumpAndSettle();
      expect(selected, same(b));
      await tester.enterText(field, '');
      await tester.pump();
      expect(find.text('方案一'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
