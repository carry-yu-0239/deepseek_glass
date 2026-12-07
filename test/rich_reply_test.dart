import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/models/appearance_settings.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/reading_metrics.dart';
import 'package:deepseek_glass/models/web_reply_citation.dart';
import 'package:deepseek_glass/ui/appearance_scope.dart';
import 'package:deepseek_glass/ui/message_bubble.dart';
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

class _ReadingAppearance extends AppearanceStore {
  @override
  Future<AppearanceSettings> read() async => const AppearanceSettings(
    readingFont: AppearanceReadingFont.serif,
    lineHeight: 1.82,
    letterSpacing: .8,
  );
}

Widget _host(
  String text, {
  bool streaming = false,
  bool reducedMotion = false,
  bool tickerEnabled = true,
  WidgetBuilder? content,
  GlassAppearanceController? appearance,
}) {
  final page = prism.PrismApp(
    theme: prism.ThemeData(
      colorScheme: prism.ColorScheme.fromSeed(
        seedColor: const Color(0xff4469e8),
      ),
    ),
    builder: (context, child) => prism.ViewScope(
      size: MediaQuery.sizeOf(context),
      isMobile: true,
      child: child!,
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
          child: TickerMode(
            enabled: tickerEnabled,
            child: SingleChildScrollView(
              child:
                  content?.call(context) ??
                  RichReply(
                    text: text,
                    scheme: prism.Theme.of(context).colorScheme,
                    streaming: streaming,
                    onOpen: (_) {},
                  ),
            ),
          ),
        ),
      ),
    ),
  );
  return appearance == null
      ? page
      : GlassAppearanceScope(controller: appearance, child: page);
}

void main() {
  testWidgets('only complete proven classroom markers are interactive', (
    tester,
  ) async {
    final markers = <String>[];
    final links = <String?>[];
    await tester.pumpWidget(
      _host(
        '',
        content: (context) => RichReply(
          text: '[C1] [D1.2] [C99] [C2](https://example.com) `[C3]` [C4',
          scheme: prism.Theme.of(context).colorScheme,
          streaming: false,
          classroomMarkers: const {'C1', 'D1.2', 'C2', 'C3', 'C4'},
          onClassroomMarker: markers.add,
          onOpen: links.add,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final semantics = tester.ensureSemantics();

    expect(find.bySemanticsLabel('查看课堂来源 C1'), findsOneWidget);
    expect(find.bySemanticsLabel('查看课堂来源 D1.2'), findsOneWidget);
    expect(find.bySemanticsLabel('无法验证的课堂来源 C99'), findsOneWidget);
    for (final id in ['C2', 'C3', 'C4']) {
      expect(find.bySemanticsLabel('查看课堂来源 $id'), findsNothing);
    }
    await tester.tap(find.text('[C1]'));
    await tester.tap(find.text('[C99]'));
    expect(markers, ['C1']);
    expect(links, isEmpty);
    semantics.dispose();
  });

  testWidgets(
    'places a verified web source between the matching and following paragraphs',
    (tester) async {
      final visited = <String?>[];
      const first = '第一段结论。';
      const second = '第二段独立说明。';
      final cite = WebReplyCitation.fromProvider({
        'url': 'https://example.com/source',
        'title': '原文',
      }, first.length)!;
      await tester.pumpWidget(
        _host(
          '',
          content: (context) => RichReply(
            text: '$first\n\n$second',
            scheme: prism.Theme.of(context).colorScheme,
            streaming: false,
            onOpen: visited.add,
            webCitations: [cite],
          ),
        ),
      );
      await tester.pumpAndSettle();
      final docs = find.byType(MarkdownBody);
      final inline = find.byKey(const ValueKey('inline-web-cite-1'));
      expect(docs, findsNWidgets(2));
      expect(
        tester.getTopLeft(inline).dy,
        greaterThan(tester.getBottomLeft(docs.first).dy),
      );
      expect(
        tester.getBottomLeft(inline).dy,
        lessThan(tester.getTopLeft(docs.last).dy),
      );
      await tester.tap(inline);
      expect(visited, ['https://example.com/source']);
    },
  );

  testWidgets('outline jumps to semantic headings and ignores fenced code', (
    tester,
  ) async {
    final intro = List.generate(18, (i) => '第一节正文第$i段。').join('\n\n');
    final finalBody = List.generate(24, (i) => '末节正文第$i段。').join('\n\n');
    final source =
        '# 第一节\n\n$intro\n\n```text\n# 这里不是章节\n```\n\n'
        '## 第二节\n\n补充阅读。\n\n## 末节\n\n$finalBody';
    final outline = splitRichReply(
      source,
    ).map(ReplyHeading.at).nonNulls.toList();
    expect(outline.map((entry) => entry.title), ['第一节', '第二节', '末节']);
    expect(source.substring(outline.last.offset).startsWith('## 末节'), isTrue);
    await tester.pumpWidget(_host(source, reducedMotion: true));
    await tester.pumpAndSettle();
    final open = find.byKey(const ValueKey('reply-outline'));
    expect(open, findsOneWidget);
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable).first);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.text('回答目录'), findsOneWidget);
    await tester.tap(
      find.byKey(ValueKey('reply-outline-target-${outline.last.offset}')),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 200));
    expect(scroll.position.pixels, greaterThan(200));
    expect(find.text('回答目录'), findsNothing);
    // Return to the reply header, then use the same stable anchor by unfolding.
    scroll.position.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.tap(open);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(ValueKey('reply-outline-target-${outline[1].offset}')),
    );
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, greaterThan(0));
  });

  test('reading time distinguishes words from CJK characters', () {
    expect(estimatedReadingMinutes('海' * 421), 2);
    expect(estimatedReadingMinutes('word ' * 221), 2);
    expect(estimatedReadingMinutes('🙂 !'), 0);
  });

  test('Mermaid exports inert vector output and keeps the source label', () {
    final svg = mermaidFlowchartSvg(
      'flowchart LR\nA["输入 &lt;b&gt;"] --> B["输出"]\nclick A "https://invalid.example"',
    )!;
    expect(svg, startsWith('<svg'));
    expect(svg, contains('marker-end="url(#arrow)"'));
    expect(svg, contains('输入 &lt;b&gt;'));
    expect(svg, isNot(contains('invalid.example')));
    expect(svg, isNot(contains('<script')));
  });

  testWidgets(
    'code wraps for narrow reading without changing the copy payload',
    (tester) async {
      String? copied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData')
              copied = (call.arguments as Map)['text'] as String;
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final code = 'final value = "${'content ' * 90}";';
      await tester.pumpWidget(_host('```dart\n$code\n```'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('code-wrap-toggle')));
      await tester.pumpAndSettle();
      expect(find.text('取消换行'), findsOneWidget);
      await tester.tap(find.text('复制代码'));
      await tester.pumpAndSettle();
      expect(copied, code);
      expect(tester.takeException(), isNull);
    },
  );

  test('table copy produces CSV with quoting and inert spreadsheet formulas', () {
    final csv = replyTableCsv(
      '| 项 | 值 |\n|---|---|\n| 负数 | -42 |\n| 公式 | =HYPERLINK("x") |\n| 双引号 | a"b |',
    );
    expect(csv, contains('"项","值"'));
    expect(csv, contains('"负数","-42"'));
    expect(csv, contains('"公式","\'=HYPERLINK(""x"")"'));
    expect(csv, contains('"双引号","a""b"'));
  });

  testWidgets(
    'display equations copy exact LaTeX without Markdown delimiters',
    (tester) async {
      String? copied;
      final channel =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      channel.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData')
          copied = (call.arguments as Map)['text'] as String?;
        return null;
      });
      addTearDown(
        () => channel.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.pumpWidget(_host(r'$$ x^2+y^2 $$'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('复制 LaTeX'));
      await tester.pumpAndSettle();
      expect(copied, 'x^2+y^2');
      await tester.pump(const Duration(seconds: 1));
    },
  );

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
      await tester.pump(const Duration(milliseconds: 33));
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

  testWidgets('A four-column CJK table scrolls without crushing the cells', (
    tester,
  ) async {
    final prefs = GlassAppearanceController(_ReadingAppearance());
    await prefs.restore();
    addTearDown(prefs.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(350, 760);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      _host(
        '''
# 概览

> 这是一段引用，保留层次但不遮挡正文。

---

| 模块名称 | 主要操作 | 可用范围 | 状态说明 |
| --- | --- | --- | --- |
| 数据准备与清理 | 导入并核对覆盖范围 | 一般业务与特殊流程 | 核对后即可继续 |
''',
        reducedMotion: true,
        appearance: prefs,
      ),
    );
    await tester.pumpAndSettle();
    final table = find.byType(Table);
    expect(table, findsOneWidget);
    expect(tester.getSize(table).width, greaterThanOrEqualTo(592));
    final styles = tester
        .widgetList<MarkdownBody>(find.byType(MarkdownBody))
        .map((w) => w.styleSheet!)
        .toList();
    final style = styles.first;
    expect(style.p!.fontFamily, 'serif');
    expect(style.p!.height, 1.82);
    expect(style.p!.letterSpacing, .8);
    expect(style.blockquote!.height, 1.82);
    expect(style.h1!.fontFamily, 'serif');
    expect(style.code!.fontFamily, 'monospace');
    expect(style.h1!.fontSize, greaterThan(style.p!.fontSize!));
    final quote = style.blockquoteDecoration! as BoxDecoration;
    expect(quote.color!.a, lessThan(.08));
    final rule = style.horizontalRuleDecoration! as BoxDecoration;
    expect((rule.border! as Border).top.width, lessThan(1));
    final horizontal = find.ancestor(
      of: table,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable &&
            (widget.axisDirection == AxisDirection.right ||
                widget.axisDirection == AxisDirection.left),
      ),
    );
    expect(horizontal, findsOneWidget);
    final state = tester.state<ScrollableState>(horizontal);
    expect(state.position.maxScrollExtent, greaterThan(200));
    await tester.drag(horizontal, const Offset(-160, 0));
    await tester.pumpAndSettle();
    expect(state.position.pixels, greaterThan(100));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Thinking stays collapsed until tapped and renders safe Markdown',
    (tester) async {
      final message = ChatMessage(
        role: 'assistant',
        content: '这是完整回答。',
        blocks: [
          {
            'type': 'thinking',
            'thinking': '''
### 推理小结

图片 ![仅显示图片替代文本](https://example.invalid/remote.png)

[普通链接](https://example.invalid/remote)
''',
          },
        ],
      );
      await tester.pumpWidget(
        _host(
          '',
          reducedMotion: true,
          content: (context) => MessageBubble(
            message: message,
            scheme: prism.Theme.of(context).colorScheme,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('reasoning-markdown')), findsNothing);
      final toggle = find.byKey(const ValueKey('toggle-reasoning'));
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      final panel = find.byKey(const ValueKey('reasoning-markdown'));
      expect(panel, findsOneWidget);
      final markdown = tester.widgetList<MarkdownBody>(
        find.descendant(of: panel, matching: find.byType(MarkdownBody)),
      );
      expect(markdown.any((body) => body.data.contains('推理小结')), isTrue);
      expect(markdown.every((body) => body.onTapLink == null), isTrue);
      expect(find.text('仅显示图片替代文本'), findsOneWidget);
      expect(
        find.descendant(of: panel, matching: find.byType(Image)),
        findsNothing,
      );
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(panel, findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  test(
    'Streaming parser freezes old blocks and bounds the parsed append tail',
    () {
      final parser = StreamingReplyParts();
      final source = List.generate(
        500,
        (i) => 'Paragraph $i: Mandarin 中文。',
      ).join('\n\n');
      final before = parser.update(source);
      final after = parser.update('$source\n\nA new packet.');
      expect(after.first, same(before.first));
      expect(after.last.text, 'A new packet.');
      expect(
        parser.parsedUnits,
        lessThanOrEqualTo(StreamingReplyParts.maxParseUnits),
      );
      expect(
        parser.update('A replaced draft.').single.text,
        'A replaced draft.',
      );
    },
  );

  test(
    'An oversized literal preview is safe and the final code is fully parsed',
    () {
      final parser = StreamingReplyParts();
      final code = List.generate(1100, (i) => 'line $i with 😀').join('\n');
      final stream = '\`\`\`dart\n$code';
      final parts = parser.update(stream);
      expect(parts.every((part) => part.kind == ReplyPartKind.literal), isTrue);
      expect(parts.map((part) => part.text).join(), stream);
      expect(
        parts.every(
          (part) => part.text.length <= StreamingReplyParts.maxParseUnits,
        ),
        isTrue,
      );
      final completed = '$stream\n\`\`\`';
      final preview = parser.update(completed);
      expect(parser.parsedUnits, 0);
      expect(preview.first, same(parts.first));
      final parsed = splitRichReply(completed).single;
      expect(parsed.kind, ReplyPartKind.code);
      expect(parsed.text, code);
      expect(parsed.closed, isTrue);
    },
  );

  testWidgets('Hidden reply stops frame reveals and catches up on return', (
    tester,
  ) async {
    const early = 'Brief first paragraph';
    const full =
        '$early and a newer unrendered packet reaches the hidden pane.';
    MarkdownBody body() =>
        tester.widget<MarkdownBody>(find.byType(MarkdownBody));

    await tester.pumpWidget(_host(early, streaming: true, reducedMotion: true));
    await tester.pumpAndSettle();
    expect(body().data, early);
    await tester.pumpWidget(_host(full, streaming: true, tickerEnabled: false));
    await tester.pump(const Duration(milliseconds: 300));
    expect(body().data, early);
    await tester.pumpWidget(_host(full, streaming: true));
    await tester.pumpAndSettle();
    expect(body().data, full);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Huge code uses a bounded lazy viewport and copies every line', (
    tester,
  ) async {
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
    final source = List.generate(
      450,
      (index) => 'final value$index = $index;',
    ).join('\n');
    await tester.pumpWidget(
      _host('\`\`\`dart\n$source\n\`\`\`', reducedMotion: true),
    );
    await tester.pumpAndSettle();
    final viewport = find.byKey(const ValueKey('lazy-code-viewport'));
    expect(viewport, findsOneWidget);
    expect(tester.getSize(viewport).height, lessThanOrEqualTo(340));
    expect(find.text('final value449 = 449;'), findsNothing);
    final first = tester.widget<Text>(find.text('final value0 = 0;'));
    final spans = (first.textSpan! as TextSpan).children!;
    expect(
      spans.whereType<TextSpan>().any(
        (span) =>
            span.text == 'final' && span.style?.fontWeight == FontWeight.w600,
      ),
      isTrue,
    );
    final list = tester.widget<ListView>(viewport);
    list.controller!.jumpTo(list.controller!.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text('final value449 = 449;'), findsOneWidget);
    await tester.tap(find.text('复制代码'));
    await tester.pump(const Duration(milliseconds: 1100));
    expect(copied, source);
    expect(tester.takeException(), isNull);
  });
}
