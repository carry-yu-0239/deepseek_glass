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
    expect(restored.accent, AppearanceAccent.ocean);
    expect(restored.glass, AppearanceGlass.ultra);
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
    await tester.tap(find.text('深色'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('accent-jade')));
    await tester.pumpAndSettle();

    expect(controller.value.theme, AppearanceTheme.dark);
    expect(controller.value.accent, AppearanceAccent.jade);
    expect((await AppearanceStore().read()).sameAs(controller.value), isTrue);
    expect(tester.takeException(), isNull);
  });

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
