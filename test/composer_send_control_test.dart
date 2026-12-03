import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/ui/composer_send_control.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/l10n.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

const _button = ValueKey('compose-control');

class _TestLocalizationsDelegate extends GlassLocalizationsDelegate {
  const _TestLocalizationsDelegate();

  @override
  Future<UiLocalizations> load(Locale locale) =>
      SynchronousFuture(GlassLocalizations());
}

Widget stage({
  required ValueChanged<ComposerSendMode> send,
  required VoidCallback voice,
  bool hasContent = true,
  bool enabled = true,
  bool recording = false,
  bool reducedMotion = false,
  double textScale = 1,
  VoidCallback? stop,
}) {
  return prism.PrismApp(
    localizationsDelegates: const [_TestLocalizationsDelegate()],
    builder: (context, child) {
      final media = MediaQuery.of(context);
      return prism.ViewScope(
        size: media.size,
        isMobile: media.size.width < 760,
        child: MediaQuery(
          data: media.copyWith(
            disableAnimations: reducedMotion,
            textScaler: TextScaler.linear(textScale),
          ),
          child: child!,
        ),
      );
    },
    home: ColoredBox(
      color: const Color(0xFFF3F5FE),
      child: Align(
        alignment: Alignment.bottomRight,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: ComposerSendControl(
            key: _button,
            enabled: enabled,
            hasContent: hasContent,
            recording: recording,
            onSend: send,
            onVoice: voice,
            onStop: stop,
            stopLabel: '取消上传',
          ),
        ),
      ),
    ),
  );
}

Future<TestGesture> hold(WidgetTester tester) async {
  final gesture = await tester.startGesture(
    tester.getCenter(find.byKey(_button)),
  );
  await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));
  await tester.pumpAndSettle();
  expect(find.text('仅推理'), findsOneWidget);
  expect(find.text('仅联网'), findsOneWidget);
  expect(find.text('节省'), findsOneWidget);
  expect(find.text('取消发送'), findsOneWidget);
  return gesture;
}

void main() {
  testWidgets('one short tap sends default, voice or stop only', (
    tester,
  ) async {
    final sent = <ComposerSendMode>[];
    var voices = 0;
    var stops = 0;
    await tester.pumpWidget(stage(send: sent.add, voice: () => voices++));
    await tester.tap(find.byKey(_button));
    await tester.pumpAndSettle();
    expect(sent, [ComposerSendMode.standard]);
    expect(voices, 0);

    await tester.pumpWidget(
      stage(send: sent.add, voice: () => voices++, hasContent: false),
    );
    await tester.tap(find.byKey(_button));
    await tester.pumpAndSettle();
    expect(voices, 1);

    await tester.pumpWidget(
      stage(send: sent.add, voice: () => voices++, recording: true),
    );
    await tester.tap(find.byKey(_button));
    await tester.pumpAndSettle();
    expect(voices, 2);

    await tester.pumpWidget(
      stage(send: sent.add, voice: () => voices++, stop: () => stops++),
    );
    await tester.tap(find.byKey(_button));
    await tester.pumpAndSettle();
    expect(stops, 1);
    expect(sent, hasLength(1));

    await tester.pumpWidget(
      stage(send: sent.add, voice: () => voices++, enabled: false),
    );
    await tester.tap(find.byKey(_button));
    await tester.pumpAndSettle();
    expect(sent, hasLength(1));
  });

  testWidgets('hold-drag-release chooses exactly once in every send mode', (
    tester,
  ) async {
    final sent = <ComposerSendMode>[];
    await tester.pumpWidget(stage(send: sent.add, voice: () {}));
    for (final (label, mode) in [
      ('仅推理', ComposerSendMode.reasoningOnly),
      ('仅联网', ComposerSendMode.webOnly),
      ('节省', ComposerSendMode.economy),
    ]) {
      final gesture = await hold(tester);
      final target = tester.getCenter(find.text(label));
      expect(target.dy, lessThan(tester.getCenter(find.byKey(_button)).dy));
      await gesture.moveTo(target);
      await tester.pump();
      final before = sent.length;
      await gesture.up();
      await tester.pumpAndSettle();
      expect(sent.length, before + 1);
      expect(sent.last, mode);
      expect(find.text('取消发送'), findsNothing);
    }
  });

  testWidgets(
    'long release on cancel, unchanged, or dragged outside does not send',
    (tester) async {
      final sent = <ComposerSendMode>[];
      await tester.pumpWidget(
        stage(send: sent.add, voice: () {}, reducedMotion: true),
      );
      final cancel = await hold(tester);
      await cancel.moveTo(tester.getCenter(find.text('取消发送')));
      await cancel.up();
      await tester.pumpAndSettle();
      expect(sent, isEmpty);

      final still = await hold(tester);
      await still.up();
      await tester.pumpAndSettle();
      expect(sent, isEmpty);

      final outside = await hold(tester);
      await outside.moveTo(tester.getCenter(find.text('节省')));
      await tester.pump();
      await outside.moveTo(const Offset(3, 3));
      await outside.up();
      await tester.pumpAndSettle();
      expect(sent, isEmpty);
      expect(find.text('节省'), findsNothing);
    },
  );

  testWidgets('keyboard can navigate menu, cancel, and choose a mode', (
    tester,
  ) async {
    final sent = <ComposerSendMode>[];
    await tester.pumpWidget(stage(send: sent.add, voice: () {}));
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'GlassSeek composer action',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(find.text('仅联网'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    expect(find.text('仅联网'), findsNothing);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'GlassSeek composer action',
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(sent, [ComposerSendMode.webOnly]);
  });

  for (final textScale in [1.0, 1.8]) {
    testWidgets(
      'short viewport at $textScale uses 48dp tap rows without sending on release',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(360, 244);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final sent = <ComposerSendMode>[];
        await tester.pumpWidget(
          stage(
            send: sent.add,
            voice: () {},
            textScale: textScale,
            reducedMotion: textScale > 1,
          ),
        );
        final gesture = await tester.startGesture(
          tester.getCenter(find.byKey(_button)),
        );
        await tester.pump(kLongPressTimeout + const Duration(milliseconds: 10));
        // The opening touch does not meet an actionable row on release.
        expect(
          find.byKey(const ValueKey('compose-mode-selector')),
          findsNothing,
        );
        expect(sent, isEmpty);
        await gesture.moveTo(const Offset(120, 95));
        await gesture.up();
        await tester.pumpAndSettle();
        final selector = find.byKey(const ValueKey('compose-mode-selector'));
        expect(selector, findsOneWidget);
        expect(sent, isEmpty);
        for (var index = 0; index < 4; index++) {
          final row = find.byKey(ValueKey('compose-mode-row-$index'));
          expect(tester.getSize(row).height, greaterThanOrEqualTo(48));
        }
        final economy = find.text('节省');
        await tester.ensureVisible(economy);
        await tester.pumpAndSettle();
        await tester.tap(economy);
        await tester.pumpAndSettle();
        expect(sent, [ComposerSendMode.economy]);
        expect(selector, findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'compact chooser cancel, and input becoming unavailable never sends',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 244);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final sent = <ComposerSendMode>[];
      await tester.pumpWidget(stage(send: sent.add, voice: () {}));

      Future<void> open() async {
        await tester.longPress(find.byKey(_button));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('compose-mode-selector')),
          findsOneWidget,
        );
      }

      await open();
      final cancel = find.text('取消发送');
      await tester.ensureVisible(cancel);
      await tester.pumpAndSettle();
      await tester.tap(cancel);
      await tester.pumpAndSettle();
      expect(sent, isEmpty);

      await open();
      await tester.pumpWidget(
        stage(send: sent.add, voice: () {}, enabled: false),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('compose-mode-selector')), findsNothing);
      expect(sent, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a mode menu is removed when no longer ready or disposed', (
    tester,
  ) async {
    final sent = <ComposerSendMode>[];
    await tester.pumpWidget(stage(send: sent.add, voice: () {}));
    final gesture = await hold(tester);
    await tester.pumpWidget(
      stage(send: sent.add, voice: () {}, enabled: false),
    );
    await tester.pumpAndSettle();
    expect(find.text('仅联网'), findsNothing);
    await gesture.up();
    expect(sent, isEmpty);

    await tester.pumpWidget(stage(send: sent.add, voice: () {}));
    final second = await hold(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await second.up();
    expect(sent, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
