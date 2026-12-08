import 'package:deepseek_glass/l10n.dart';
import 'dart:ui' show SemanticsAction;

import 'package:deepseek_glass/models/generation_overrides.dart';
import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/screens/generation_preferences_sheet.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

const _effort = ValueKey('conversation-effort-slider');
const _apply = ValueKey('conversation-settings-apply');

Future<void> _openPreferences(
  WidgetTester tester, {
  required Size viewport,
  double textScale = 1,
  bool mobile = true,
  GenerationOverrides initial = const GenerationOverrides(),
  required ValueChanged<GenerationOverrides?> onClose,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = viewport;
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    prism.PrismApp(
      theme: prism.ThemeData(
        colorScheme: prism.ColorScheme.fromSeed(
          seedColor: const Color(0xff696969),
        ),
      ),
      localizationsDelegates: const [GlassLocalizationsDelegate()],
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: prism.ViewScope(size: viewport, isMobile: mobile, child: child!),
      ),
      home: Builder(
        builder: (context) => prism.PrismScaffold(
          bar: const PreferredSize(
            preferredSize: Size.zero,
            child: SizedBox.shrink(),
          ),
          body: Center(
            child: prism.TextButton(
              onPressed: () async => onClose(
                await showGenerationPreferences(
                  context,
                  title: '对话配置',
                  initial: initial,
                  resolve: (overrides) => GenerationOverrides.resolve(
                    global: const GenerationSettings(),
                    chat: overrides,
                  ),
                ),
              ),
              child: const Text('配置'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('配置'));
  await tester.pumpAndSettle();
}

Future<void> _touch(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('landscape uses five single tracks and one stepped slider', (
    tester,
  ) async {
    GenerationOverrides? applied;
    await _openPreferences(
      tester,
      viewport: const Size(1050, 680),
      mobile: false,
      onClose: (value) => applied = value,
    );
    final sheet = find.byType(GenerationPreferencesSheet);
    expect(
      find.descendant(
        of: sheet,
        matching: find.byWidgetPredicate(
          (widget) => widget is prism.SegmentedControl,
        ),
      ),
      findsNWidgets(5),
    );
    expect(
      find.descendant(of: sheet, matching: find.byType(prism.LiquidGlass)),
      findsNothing,
    );
    final slider = find.byKey(_effort);
    expect(tester.widget<prism.Slider>(slider).divisions, 3);
    expect(tester.getSemantics(slider).getSemanticsData().value, '继承（高）');
    expect(
      tester
          .getSemantics(slider)
          .getSemanticsData()
          .hasAction(SemanticsAction.increase),
      isTrue,
    );
    final gesture = find.descendant(
      of: slider,
      matching: find.byType(GestureDetector),
    );
    Focus.of(tester.element(gesture)).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(tester.getSemantics(slider).getSemanticsData().value, '低');

    await tester.drag(slider, tester.getSize(slider).centerRight(Offset.zero));
    await tester.pumpAndSettle();
    expect(tester.getSemantics(slider).getSemanticsData().value, '最高');
    await _touch(tester, find.byKey(_apply));
    expect(applied, const GenerationOverrides(effort: 'max'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('large text preserves every option and resets to inheritance', (
    tester,
  ) async {
    GenerationOverrides? applied;
    await _openPreferences(
      tester,
      viewport: const Size(320, 650),
      textScale: 2.4,
      initial: const GenerationOverrides(search: false, effort: 'max'),
      onClose: (value) => applied = value,
    );
    final search = find.byKey(const ValueKey('conversation-setting-search'));
    await _touch(
      tester,
      find.descendant(of: search, matching: find.text('继承')),
    );
    final slider = find.byKey(_effort);
    await tester.ensureVisible(slider);
    await tester.pumpAndSettle();
    await tester.tapAt(
      tester.getTopLeft(slider) + Offset(10, tester.getSize(slider).height / 2),
    );
    await tester.pumpAndSettle();
    await _touch(tester, find.byKey(_apply));
    expect(applied, const GenerationOverrides());
    expect(tester.takeException(), isNull);
  });
}
