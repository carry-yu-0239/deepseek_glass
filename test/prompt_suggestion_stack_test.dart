import 'package:deepseek_glass/ui/prompt_suggestion_stack.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

const _deck = ValueKey('suggestion-stack');
const _toggle = ValueKey('prompt-suggestions-toggle');
const _suggestions = [
  PromptSuggestion(
    title: '复盘最近的课程',
    prompt: '帮我复盘最近的课程，指出还可以练习的部分。',
    subtitle: '把看过的重点整理成复习提纲。',
    actionLabel: '整理重点',
  ),
  PromptSuggestion(
    title: '继续整理设计项目',
    prompt: '请根据设计项目的对话整理还没有完成的任务。',
    subtitle: '延续上次的设计思路，梳理下一步。',
    actionLabel: '继续整理',
  ),
  PromptSuggestion(
    title: '分析最新进展',
    prompt: '分析最新进展和仍待确认的行动。',
    actionLabel: '查看进展',
  ),
];

Widget _stage({
  List<PromptSuggestion> suggestions = _suggestions,
  required ValueChanged<PromptSuggestion> onSelected,
  bool reduceMotion = false,
  double maxHeight = 308,
}) => prism.PrismApp(
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
    child: child!,
  ),
  home: ColoredBox(
    color: const Color(0xFFF3F5FE),
    child: Center(
      child: SizedBox(
        width: 330,
        child: PromptSuggestionStack(
          key: _deck,
          suggestions: suggestions,
          onSelected: onSelected,
          maxHeight: maxHeight,
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets(
    'compact stack shows one suggestion and carries the actual prompt',
    (tester) async {
      final selected = <PromptSuggestion>[];
      await tester.pumpWidget(_stage(onSelected: selected.add));
      await tester.pumpAndSettle();
      expect(find.text('复盘最近的课程'), findsOneWidget);
      expect(find.text('把看过的重点整理成复习提纲。'), findsOneWidget);
      expect(find.text('继续整理设计项目'), findsNothing);
      expect(tester.getSize(find.byKey(_deck)).height, lessThan(90));
      await tester.tap(find.text('复盘最近的课程'));
      expect(selected, [_suggestions.first]);
      expect(selected.single.prompt, _suggestions.first.prompt);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('swipe up opens the stack and dragging down at top closes it', (
    tester,
  ) async {
    final selected = <PromptSuggestion>[];
    await tester.pumpWidget(_stage(onSelected: selected.add, maxHeight: 260));
    await tester.drag(find.text('复盘最近的课程'), const Offset(0, -90));
    await tester.pumpAndSettle();
    expect(find.text('继续整理设计项目'), findsOneWidget);
    expect(tester.getSize(find.byKey(_deck)).height, lessThanOrEqualTo(260));
    expect(selected, isEmpty);

    await tester.drag(find.text('复盘最近的课程'), const Offset(0, 95));
    await tester.pumpAndSettle();
    expect(find.text('继续整理设计项目'), findsNothing);
    expect(selected, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'expand button, bounded list, and action pill all work with reduced motion',
    (tester) async {
      final selected = <PromptSuggestion>[];
      await tester.pumpWidget(
        _stage(onSelected: selected.add, reduceMotion: true, maxHeight: 202),
      );
      await tester.tap(find.byKey(_toggle));
      await tester.pump();
      expect(find.text('继续整理设计项目'), findsOneWidget);
      expect(tester.getSize(find.byKey(_deck)).height, lessThanOrEqualTo(202));

      await tester.ensureVisible(find.text('查看进展'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('查看进展'));
      expect(selected, [_suggestions.last]);

      await tester.tap(find.byKey(_toggle));
      await tester.pump();
      expect(find.text('继续整理设计项目'), findsNothing);
      expect(selected, hasLength(1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('keyboard can expand recommendations without choosing one', (
    tester,
  ) async {
    final selected = <PromptSuggestion>[];
    await tester.pumpWidget(_stage(onSelected: selected.add));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('继续整理设计项目'), findsOneWidget);
    expect(selected, isEmpty);
  });

  testWidgets('zero or one recommendation needs no expansion control', (
    tester,
  ) async {
    await tester.pumpWidget(_stage(onSelected: (_) {}, suggestions: const []));
    expect(tester.getSize(find.byKey(_deck)).height, 0);
    await tester.pumpWidget(
      _stage(onSelected: (_) {}, suggestions: [_suggestions.first]),
    );
    expect(find.text('复盘最近的课程'), findsOneWidget);
    expect(find.byKey(_toggle), findsNothing);
  });
}
