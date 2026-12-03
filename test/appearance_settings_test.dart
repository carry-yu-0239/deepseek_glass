import 'package:deepseek_glass/models/appearance_settings.dart';
import 'package:deepseek_glass/screens/appearance_sheet.dart';
import 'package:deepseek_glass/ui/appearance_backdrop.dart';
import 'package:deepseek_glass/ui/appearance_scope.dart';
import 'package:deepseek_glass/ui/appearance_workspace.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('every appearance preference survives a store restart', () async {
    const expected = AppearanceSettings(
      theme: AppearanceTheme.dark,
      accent: AppearanceAccent.jade,
      glass: AppearanceGlass.standard,
      background: AppearanceBackground.aurora,
      font: AppearanceFont.extraLarge,
      readingFont: AppearanceReadingFont.serif,
      lineHeight: 1.85,
      letterSpacing: .6,
      haptics: AppearanceHaptics.soft,
    );
    await AppearanceStore().write(expected);
    expect((await AppearanceStore().read()).sameAs(expected), isTrue);
  });

  test('malformed and old preferences recover field by field', () async {
    final store = AppearanceStore();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('glassseek_appearance_v1', '{');
    expect((await store.read()).sameAs(const AppearanceSettings()), isTrue);
    await prefs.setString(
      'glassseek_appearance_v1',
      '{"theme":"dark","accent":"unknown","glass":3}',
    );
    final restored = await store.read();
    expect(restored.theme, AppearanceTheme.dark);
    expect(restored.accent, AppearanceAccent.gray);
    expect(restored.glass, AppearanceGlass.ultra);
    expect(restored.readingFont, AppearanceReadingFont.system);
    expect(restored.lineHeight, 1.5);
    expect(restored.letterSpacing, 0);
    final normalized = AppearanceSettings.fromJson({
      'readingFont': 'unknown',
      'lineHeight': 900,
      'letterSpacing': -22,
    });
    expect(normalized.readingFont, AppearanceReadingFont.system);
    expect(normalized.lineHeight, AppearanceSettings.maxLineHeight);
    expect(normalized.letterSpacing, AppearanceSettings.minLetterSpacing);
  });

  test(
    'new appearances are gray without changing a stored accent or background',
    () async {
      final store = AppearanceStore();
      expect((await store.read()).accent, AppearanceAccent.gray);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'glassseek_appearance_v1',
        '{"accent":"ocean","background":"aurora"}',
      );
      final restored = await store.read();
      expect(restored.accent, AppearanceAccent.ocean);
      expect(restored.background, AppearanceBackground.aurora);
    },
  );

  test('gray Prism palette stays neutral and readable in both themes', () {
    for (final brightness in Brightness.values) {
      final scheme = AppearanceAccent.gray.schemeOf(brightness);
      final r = scheme.primary.r;
      expect(scheme.primary.g, r);
      expect(scheme.primary.b, r);
      expect(r, inExclusiveRange(0.0, 1.0));
      final foreground = scheme.onPrimary.computeLuminance();
      final background = scheme.primary.computeLuminance();
      final ratio = foreground > background
          ? (foreground + .05) / (background + .05)
          : (background + .05) / (foreground + .05);
      expect(ratio, greaterThanOrEqualTo(4.5));
    }
  });

  test('reading typography does not replace text size, weight or color', () {
    const settings = AppearanceSettings(
      readingFont: AppearanceReadingFont.monospace,
      lineHeight: 1.8,
      letterSpacing: .5,
    );
    const base = TextStyle(
      fontSize: 16,
      fontWeight: FontWeight.w600,
      color: Color(0xFF223344),
    );
    final style = settings.applyReadingTypography(base);
    expect(style.fontFamily, 'monospace');
    expect(style.height, 1.8);
    expect(style.letterSpacing, .5);
    expect(style.fontSize, base.fontSize);
    expect(style.fontWeight, base.fontWeight);
    expect(style.color, base.color);
    expect(
      const AppearanceSettings().applyReadingTypography(base).fontFamily,
      isNull,
    );
  });

  testWidgets('changing a Prism appearance control saves and previews it', (
    tester,
  ) async {
    final store = AppearanceStore();
    final controller = GlassAppearanceController(store);
    addTearDown(controller.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      GlassAppearanceScope(
        controller: controller,
        child: prism.PrismApp(
          home: const prism.PrismScaffold(
            bar: PreferredSize(
              preferredSize: Size.zero,
              child: SizedBox.shrink(),
            ),
            body: GlassAppearanceSheet(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('灰色'), findsOneWidget);
    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('accent-jade')));
    await tester.pumpAndSettle();

    expect(controller.value.theme, AppearanceTheme.dark);
    expect(controller.value.accent, AppearanceAccent.jade);
    expect((await AppearanceStore().read()).sameAs(controller.value), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'reading controls preview and persist family, height and spacing',
    (tester) async {
      final store = AppearanceStore();
      final controller = GlassAppearanceController(store);
      addTearDown(controller.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        GlassAppearanceScope(
          controller: controller,
          child: const prism.PrismApp(
            home: prism.PrismScaffold(
              bar: PreferredSize(
                preferredSize: Size.zero,
                child: SizedBox.shrink(),
              ),
              body: GlassAppearanceSheet(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final font = find.text('等宽');
      await tester.ensureVisible(font);
      await tester.pumpAndSettle();
      await tester.tap(font);
      await tester.pumpAndSettle();

      Future<void> slide(String key) async {
        final control = find.byKey(ValueKey(key));
        await tester.ensureVisible(control);
        await tester.pumpAndSettle();
        final box = tester.getRect(control);
        await tester.tapAt(box.centerRight - const Offset(24, 0));
        await tester.pumpAndSettle();
      }

      await slide('appearance-line-height');
      await slide('appearance-letter-spacing');

      final preview = tester.widget<Text>(
        find.byKey(const ValueKey('appearance-reading-preview')),
      );
      expect(preview.style?.fontFamily, 'monospace');
      expect(preview.style?.height, greaterThan(1.5));
      expect(preview.style?.letterSpacing, greaterThan(0.0));
      expect(controller.value.font, AppearanceFont.system);
      expect((await store.read()).sameAs(controller.value), isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('wide mode adds history and keeps the conversation mounted', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const prism.PrismApp(
        home: prism.PrismScaffold(
          bar: PreferredSize(
            preferredSize: Size.zero,
            child: SizedBox.shrink(),
          ),
          body: GlassWorkspaceLayout(
            history: Text('History'),
            conversation: _WorkspaceProbe(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final before = tester.state(find.byType(_WorkspaceProbe));
    expect(find.text('History'), findsNothing);
    tester.view.physicalSize = const Size(1024, 768);
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('tablet-history-pane')), findsOneWidget);
    expect(find.text('History'), findsOneWidget);
    expect(tester.state(find.byType(_WorkspaceProbe)), same(before));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the backdrop respects reduce motion', (tester) async {
    await tester.pumpWidget(
      prism.PrismApp(
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: const GlassAppearanceBackdrop(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final surfaces = tester.widgetList<AnimatedContainer>(
      find.descendant(
        of: find.byType(GlassAppearanceBackdrop),
        matching: find.byType(AnimatedContainer),
      ),
    );
    expect(surfaces, hasLength(3));
    expect(
      surfaces.every((widget) => widget.duration == Duration.zero),
      isTrue,
    );
  });

  testWidgets('haptic strength changes the platform feedback request', (
    tester,
  ) async {
    final feedback = <String?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          feedback.add(call.arguments as String?);
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });
    await playGlassFeedbackLevel(AppearanceHaptics.off);
    await playGlassFeedbackLevel(AppearanceHaptics.soft);
    await playGlassFeedbackLevel(AppearanceHaptics.standard, primary: true);
    await playGlassFeedbackLevel(AppearanceHaptics.strong, primary: true);

    expect(feedback, [
      'HapticFeedbackType.selectionClick',
      'HapticFeedbackType.mediumImpact',
      'HapticFeedbackType.heavyImpact',
    ]);
  });
}

class _WorkspaceProbe extends StatefulWidget {
  const _WorkspaceProbe();

  @override
  State<_WorkspaceProbe> createState() => _WorkspaceProbeState();
}

class _WorkspaceProbeState extends State<_WorkspaceProbe> {
  @override
  Widget build(BuildContext context) => const Text('Conversation');
}
