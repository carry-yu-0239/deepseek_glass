import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/ui/glass_controls.dart';
import 'package:deepseek_glass/ui/message_bubble.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

const _row = ValueKey('reply-action-row');
const _metadata = ValueKey('reply-metadata');

Widget _host({
  required List<String> actions,
  double width = 320,
  bool reduceMotion = false,
  bool dark = false,
  ValueChanged<ChatMessage>? save,
}) {
  final palette = prism.ColorScheme.fromSeed(
    seedColor: const Color(0xff4469e8),
    brightness: dark ? Brightness.dark : Brightness.light,
  );
  final prior = ChatMessage(
    role: 'assistant',
    id: 'reply',
    versionId: 'previous',
    content: '上一版回答。',
  );
  return prism.PrismApp(
    theme: prism.ThemeData(colorScheme: palette),
    darkTheme: prism.ThemeData(colorScheme: palette),
    themeMode: dark ? prism.ThemeMode.dark : prism.ThemeMode.light,
    localizationsDelegates: const [GlassLocalizationsDelegate()],
    builder: (context, child) => prism.ViewScope(
      size: MediaQuery.sizeOf(context),
      isMobile: false,
      child: child!,
    ),
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          disableAnimations: reduceMotion,
          textScaler: const TextScaler.linear(1.8),
        ),
        child: prism.PrismScaffold(
          bar: const PreferredSize(
            preferredSize: Size.zero,
            child: SizedBox.shrink(),
          ),
          body: Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: width,
              child: MessageBubble(
                message: ChatMessage(
                  role: 'assistant',
                  id: 'reply',
                  versionId: 'current',
                  content: '这是可以引用的回答。',
                  generation: const GenerationSettings(),
                  previousReplies: [ReplyVersion.freeze(prior)],
                ),
                scheme: palette,
                onLessonNote: save,
                onQuote: () => actions.add('quote'),
                onSaveKnowledge: () => actions.add('save'),
                onCopyLocation: () async => actions.add('location'),
                onSpeak: () => actions.add('speak'),
                onRetry: () => actions.add('retry'),
                onRetryOriginal: () => actions.add('retry-original'),
                onSelectVersion: actions.add,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'lesson note receives the displayed version without promoting it',
    (tester) async {
      ChatMessage? saved;
      await tester.pumpWidget(
        _host(actions: [], width: 540, save: (m) => saved = m),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('版本 2/2'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('记到本课笔记'));
      expect(saved?.versionId, 'previous');
      expect(saved?.content, '上一版回答。');
      expect(
        tester
            .widget<MessageBubble>(find.byType(MessageBubble))
            .message
            .versionId,
        'current',
      );
    },
  );
  testWidgets('reply puts metadata above one quiet accessible action row', (
    tester,
  ) async {
    final actions = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        actions.add((call.arguments as Map)['text'] as String);
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(_host(actions: actions, dark: true));
    await tester.pumpAndSettle();
    final row = find.byKey(_row);
    final metadata = find.byKey(_metadata);
    final directLabels = ['复制回复', '引用追问', '朗读', '重新生成', '更多回复操作'];
    final y = tester.getCenter(find.byTooltip(directLabels.first)).dy;
    for (final label in directLabels) {
      final control = find.descendant(of: row, matching: find.byTooltip(label));
      expect(control, findsOneWidget);
      expect(tester.getSize(control), const Size.square(48));
      expect(tester.getCenter(control).dy, y);
    }
    expect(
      find.descendant(of: row, matching: find.byType(prism.LiquidGlass)),
      findsNothing,
    );
    expect(
      find.descendant(of: row, matching: find.byType(prism.TonalButtonTheme)),
      findsNothing,
    );
    expect(
      find.descendant(of: metadata, matching: find.text('Flash')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: metadata, matching: find.text('版本 2/2')),
      findsOneWidget,
    );
    expect(tester.getBottomLeft(metadata).dy, lessThanOrEqualTo(y));
    expect(find.text('收藏'), findsNothing);

    await tester.tap(find.byTooltip('复制回复'));
    await tester.pump();
    expect(find.byTooltip('已复制'), findsOneWidget);
    await tester.tap(find.byTooltip('引用追问'));
    await tester.tap(find.byTooltip('朗读'));
    await tester.tap(find.byTooltip('重新生成'));
    expect(actions, ['这是可以引用的回答。', 'quote', 'speak', 'retry']);

    final more = find.byTooltip('更多回复操作');
    final menu = tester.widget<GlassActionMenu>(find.byType(GlassActionMenu));
    expect(menu.items.map((item) => item.label), ['收藏', '复制定位链接', '按原参数重试']);
    expect(menu.items.map((item) => item.glyph).toSet(), hasLength(3));
    await tester.tap(more);
    await tester.pumpAndSettle();
    await tester.tap(find.text('收藏'));
    await tester.pumpAndSettle();
    expect(actions.last, 'save');

    await tester.tap(find.text('版本 2/2'));
    await tester.pumpAndSettle();
    expect(find.text('版本 1/2'), findsOneWidget);
    expect(find.text('上一版回答。', findRichText: true), findsOneWidget);
    expect(find.byTooltip('引用追问'), findsNothing);
    await tester.tap(find.text('使用此版本'));
    expect(actions.last, 'previous');
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow reply moves secondary actions into the same flat menu', (
    tester,
  ) async {
    final actions = <String>[];
    await tester.pumpWidget(
      _host(actions: actions, width: 180, reduceMotion: true),
    );
    await tester.pumpAndSettle();
    final row = find.byKey(_row);
    expect(tester.getSize(row).width, lessThanOrEqualTo(180));
    expect(find.byTooltip('朗读'), findsNothing);
    expect(find.byTooltip('重新生成'), findsNothing);
    final menu = find.byType(GlassActionMenu);
    expect(tester.widget<GlassActionMenu>(menu).quiet, isTrue);
    await tester.tap(find.byTooltip('更多回复操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('重新生成'));
    await tester.pumpAndSettle();
    expect(actions, ['retry']);
    expect(tester.takeException(), isNull);
  });
}
