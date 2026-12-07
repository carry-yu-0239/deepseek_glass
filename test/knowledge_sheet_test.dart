import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/models/knowledge_entry.dart';
import 'package:deepseek_glass/models/message_quote.dart';
import 'package:deepseek_glass/screens/knowledge_sheet.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

KnowledgeEntry _item(String id, String body, String title) => KnowledgeEntry(
  id: id,
  sourceChatId: 'source',
  blockId: 'reply:0',
  quote: MessageQuote.capture(
    const MessageOrigin('reply', 'v1'),
    body,
    0,
    body.length,
  ),
  title: title,
  savedAt: DateTime.utc(2026, 12, 7),
  tags: ['考试复习'],
);

void main() {
  testWidgets(
    'knowledge search operates on authorized cards; revoked cards disclose no text',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final actual = _item(
        '0db6b434-73b6-4ec9-81b4-57ee7caea2ff',
        '原文中的范式定义',
        '数据库',
      );
      final revoked = _item(
        '23ad28be-52cd-4437-bb7a-b6272d7a389e',
        '已撤回秘密',
        '已撤回标题',
      );
      KnowledgeChoice? chosen;
      await tester.pumpWidget(
        prism.PrismApp(
          theme: prism.ThemeData(
            colorScheme: prism.ColorScheme.fromSeed(
              seedColor: const Color(0xff696969),
            ),
          ),
          localizationsDelegates: const [GlassLocalizationsDelegate()],
          builder: (context, child) => prism.ViewScope(
            isMobile: true,
            size: MediaQuery.sizeOf(context),
            child: child!,
          ),
          home: Builder(
            builder: (context) => prism.PrismScaffold(
              bar: const PreferredSize(
                preferredSize: Size.zero,
                child: SizedBox.shrink(),
              ),
              body: Center(
                child: prism.TextButton(
                  onPressed: () async {
                    chosen = await prism.showFormSheet<KnowledgeChoice>(
                      context: context,
                      builder: (_) => KnowledgeSheet(
                        entries: [actual, revoked],
                        isAvailable: (entry) => entry.id == actual.id,
                        canQuote: (entry) => entry.id == actual.id,
                        remove: (_) async {},
                      ),
                    );
                  },
                  child: const Text('打开收藏'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开收藏'));
      await tester.pumpAndSettle();
      expect(find.text('原文不可用'), findsOneWidget);
      expect(find.text('已撤回秘密'), findsNothing);
      expect(find.text('已撤回标题'), findsNothing);
      await tester.enterText(find.byType(EditableText), '秘密');
      await tester.pumpAndSettle();
      expect(find.text('没有匹配的收藏'), findsOneWidget);
      await tester.enterText(find.byType(EditableText), '考试复习');
      await tester.pumpAndSettle();
      expect(find.text('数据库'), findsOneWidget);
      await tester.tap(find.text('引用到对话'));
      await tester.pumpAndSettle();
      expect(chosen?.entry, same(actual));
      expect(chosen?.quote, true);
    },
  );
}
