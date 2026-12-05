import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/models/chat_message.dart';
import 'package:deepseek_glass/ui/attachment_preview.dart';
import 'package:deepseek_glass/ui/message_bubble.dart';
import 'package:flutter/material.dart' as material;
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

Widget _host(
  ChatMessage message, {
  VoidCallback? onEdit,
  Widget? liveStatus,
  bool reducedMotion = false,
  double scale = 1,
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
        data: MediaQuery.of(context).copyWith(
          disableAnimations: reducedMotion,
          textScaler: TextScaler.linear(scale),
        ),
        child: material.Theme(
          data: material.ThemeData(),
          child: Center(
            child: SizedBox(
              width: 320,
              child: SingleChildScrollView(
                child: MessageBubble(
                  message: message,
                  scheme: prism.Theme.of(context).colorScheme,
                  onEdit: onEdit,
                  liveStatus: liveStatus,
                ),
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
    'keeps sent attachments directly under the message, before edit',
    (tester) async {
      final message = ChatMessage(
        role: 'user',
        content: '请整理这份讲义。',
        attachments: ['lecture.pdf'],
      );
      var edits = 0;
      await tester.pumpWidget(_host(message, onEdit: () => edits++));
      await tester.pumpAndSettle();

      final text = find.text(message.content);
      final bubble = find
          .ancestor(of: text, matching: find.byType(prism.LiquidGlass))
          .first;
      final strip = find.byType(AttachmentStrip);
      final filename = find.text('lecture.pdf');
      final edit = find.byWidgetPredicate(
        (widget) => widget is prism.IconButton && widget.tooltip == '编辑提问',
      );
      expect(strip, findsOneWidget);
      expect(filename, findsOneWidget);
      expect(edit, findsOneWidget);
      expect(
        tester.getTopLeft(strip).dy,
        closeTo(tester.getBottomLeft(bubble).dy, 1),
      );
      expect(
        tester.getTopLeft(edit).dy,
        greaterThan(tester.getBottomLeft(filename).dy),
      );
      expect(tester.getTopRight(strip).dx, tester.getTopRight(bubble).dx);
      await tester.tap(edit);
      expect(edits, 1);

      await tester.pumpWidget(
        _host(
          ChatMessage(role: 'user', content: '', attachments: ['brief.md']),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AttachmentStrip), findsOneWidget);
      expect(find.text('brief.md'), findsOneWidget);
      expect(find.text('lecture.pdf'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'one live indicator shares the assistant badge before and during thinking',
    (tester) async {
      final message = ChatMessage(
        role: 'assistant',
        content: '',
        status: MessageStatus.pending,
      );
      final phase = ValueNotifier('正在思考 · 0 秒');
      addTearDown(phase.dispose);
      Widget status() => ValueListenableBuilder<String>(
        valueListenable: phase,
        builder: (_, value, _) => Text(value),
      );
      await tester.pumpWidget(_host(message, liveStatus: status(), scale: 1.6));

      final badge = find.byKey(const ValueKey('assistant-badge'));
      final progress = find.byType(prism.ActivityIndicator);
      final reasoning = find.byKey(const ValueKey('toggle-reasoning'));
      // PrismApp's async localization must mount the route first. A live
      // activity indicator deliberately prevents pumpAndSettle afterwards.
      for (var frame = 0; frame < 10 && badge.evaluate().isEmpty; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      void verifyBadge(String label) {
        expect(progress, findsOneWidget);
        expect(find.descendant(of: badge, matching: progress), findsOneWidget);
        expect(
          find.descendant(of: badge, matching: find.text(label)),
          findsOneWidget,
        );
        expect(
          tester.getCenter(find.text(label)).dy,
          closeTo(tester.getCenter(find.text('DeepSeek')).dy, 1),
        );
        expect(tester.takeException(), isNull);
      }

      verifyBadge('正在思考 · 0 秒');
      expect(reasoning, findsNothing);
      message.status = MessageStatus.streaming;
      message.blocks = [
        {'type': 'thinking', 'thinking': '先找出定义，然后比较应用场景。'},
      ];
      await tester.pumpWidget(_host(message, liveStatus: status(), scale: 1.6));
      phase.value = '正在思考 · 1 秒';
      await tester.pump();
      verifyBadge('正在思考 · 1 秒');
      expect(find.text('思考过程'), findsOneWidget);
      await tester.tap(reasoning);
      await tester.pump();
      expect(find.byKey(const ValueKey('reasoning-markdown')), findsOneWidget);
      verifyBadge('正在思考 · 1 秒');

      message.status = MessageStatus.completed;
      message.content = '这里是回答。';
      await tester.pumpWidget(_host(message, liveStatus: status(), scale: 1.6));
      await tester.pumpAndSettle();
      expect(progress, findsNothing);
      expect(find.text('正在思考 · 1 秒'), findsNothing);
      expect(find.text('思考过程'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('reduced motion keeps the status without mounting a ticker', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        ChatMessage(
          role: 'assistant',
          content: '',
          status: MessageStatus.pending,
        ),
        reducedMotion: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('assistant-badge')),
        matching: find.text('正在生成'),
      ),
      findsOneWidget,
    );
    expect(find.byType(prism.ActivityIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
