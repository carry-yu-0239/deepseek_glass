import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/ui/rich_flowchart.dart';
import 'package:deepseek_glass/ui/rich_reply.dart';
import 'package:flutter/material.dart' as material;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

Widget _host(
  String text, {
  bool streaming = false,
  bool reducedMotion = false,
}) {
  return prism.PrismApp(
    theme: prism.ThemeData(
      colorScheme: prism.ColorScheme.fromSeed(
        seedColor: const Color(0xff4469e8),
      ),
    ),
    localizationsDelegates: const [
      GlassLocalizationsDelegate(),
      ...GlobalMaterialLocalizations.delegates,
    ],
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reducedMotion),
        child: material.Theme(
          data: material.ThemeData(),
          child: SingleChildScrollView(
            child: RichReply(
              text: text,
              scheme: prism.Theme.of(context).colorScheme,
              streaming: streaming,
              onOpen: (_) {},
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  test(
    'Separates code and LaTeX and does not interpret delimiters in code',
    () {
      final parts = splitRichReply(r'''
公式 $x+y$ 如下。

````python
print("$$")
```
````

$$
\sum_{i=1}^n i
$$

\[
x = 1
\]
''');
      expect(parts.map((part) => part.kind), const [
        ReplyPartKind.markdown,
        ReplyPartKind.code,
        ReplyPartKind.equation,
        ReplyPartKind.equation,
      ]);
      expect(parts[1].language, 'python');
      expect(parts[1].text, 'print("\$\$")\n```');
      expect(parts[1].closed, isTrue);
      expect(parts[2].text, r'\sum_{i=1}^n i');
      expect(parts[3].text, 'x = 1');
      final pending = splitRichReply(
        '```mermaid\nflowchart TD\nA --> B',
      ).single;
      expect(pending.closed, isFalse);
      expect(pending.text, 'flowchart TD\nA --> B');
    },
  );

  test('Parses bounded Mermaid branches, labels, links and cycles', () {
    final flow = parseMermaidFlowchart('''
flowchart LR
A[开始] --> B{继续吗}
B -->|是| C(运行) & D((记录))
C -.-> A
D -- 完成 --> E([结束])
click C "https://invalid.example"
style A fill:red
''')!;
    expect(flow.direction, 'LR');
    expect(flow.nodes.map((node) => node.label), [
      '开始',
      '继续吗',
      '运行',
      '记录',
      '结束',
    ]);
    expect(flow.nodes[1].shape, FlowNodeShape.decision);
    expect(flow.edges.length, 5);
    expect(flow.edges.where((edge) => edge.label == '是'), hasLength(2));
    expect(flow.edges.where((edge) => edge.dotted).single.to, 'A');
    expect(flow.edges.last.label, '完成');
    expect(parseMermaidFlowchart('sequenceDiagram\nA->>B: hi'), isNull);
  });

  testWidgets(
    'Renders formulas and flowchart and copies an individual code block',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(370, 810);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await tester.pumpWidget(
        _host(r'''
行内 $x^2$ 与 \(y^2\)。

$$\frac{a}{b}$$

```dart
final n = 1;
```

```mermaid
flowchart LR
A[开始] --> B{判断}
```
''', reducedMotion: true),
      );
      await tester.pumpAndSettle();
      expect(find.byType(Math), findsNWidgets(3));
      expect(find.text('开始'), findsOneWidget);
      expect(find.text('判断'), findsOneWidget);
      expect(find.text('复制代码'), findsNWidgets(2));
      final styled = tester
          .widgetList<Text>(find.byType(Text))
          .where((text) => text.textSpan?.toPlainText() == 'final n = 1;')
          .single;
      final span = styled.textSpan! as TextSpan;
      expect(
        span.children!.whereType<TextSpan>().any(
          (node) =>
              node.toPlainText() == 'final' &&
              node.style?.fontWeight == FontWeight.w600,
        ),
        isTrue,
      );
      await tester.tap(find.text('复制代码').first);
      await tester.pump(const Duration(milliseconds: 50));
      expect(copied, 'final n = 1;');
      expect(find.text('已复制'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1100));
      expect(find.text('复制代码'), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'Stream reveals packets incrementally and snaps with reduced motion',
    (tester) async {
      const start = 'First paragraph';
      const end = 'Second paragraph has more than twenty characters: 😀.';
      List<String> rendered() => tester
          .widgetList<MarkdownBody>(find.byType(MarkdownBody))
          .map((widget) => widget.data)
          .toList();

      const full = '$start. $end';
      await tester.pumpWidget(_host(start, streaming: true));
      await tester.pumpAndSettle();
      expect(rendered(), [start]);
      await tester.pumpWidget(_host(full, streaming: true));
      expect(rendered(), [start]);
      await tester.pump(const Duration(milliseconds: 25));
      final partial = rendered().single;
      expect(partial.length, greaterThan(start.length));
      expect(partial, isNot(full));
      expect(full.startsWith(partial), isTrue);
      await tester.pumpWidget(
        _host(full, streaming: true, reducedMotion: true),
      );
      expect(rendered(), [full]);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
