import 'dart:async';

import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/models/appearance_settings.dart';
import 'package:deepseek_glass/screens/appearance_sheet.dart';
import 'package:deepseek_glass/ui/appearance_scope.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/l10n.dart';
import 'package:prism_ui/prism_ui.dart' as prism;
import 'package:shared_preferences/shared_preferences.dart';

class _Strings extends GlassLocalizationsDelegate {
  const _Strings();

  @override
  Future<UiLocalizations> load(Locale locale) =>
      SynchronousFuture(GlassLocalizations());
}

double _contrast(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return (x > y ? x + .05 : y + .05) / (x > y ? y + .05 : x + .05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('manual and automatic themes keep only one saved source', () async {
    final store = AppearanceStore();
    expect((await store.read()).accent, AppearanceAccent.gray);
    final legacy = AppearanceSettings.fromJson({
      'accent': 'ocean',
      'background': 'aurora',
      'customSeed': 0xff123456,
    });
    expect(legacy.accent, AppearanceAccent.ocean);
    expect(legacy.background, AppearanceBackground.aurora);
    expect(legacy.customSeed, isNull);
    final custom = legacy.copyWith(
      accent: AppearanceAccent.custom,
      customSeed: 0xffc56d08,
    );
    expect(custom.copyWith(theme: AppearanceTheme.dark).customSeed, 0xffc56d08);
    await store.write(custom);
    expect((await store.read()).sameAs(custom), isTrue);
    final automatic = custom.copyWith(accent: AppearanceAccent.system);
    await store.write(automatic);
    expect((await store.read()).customSeed, isNull);
    expect(automatic.toJson(), isNot(contains('customSeed')));
    expect(
      AppearanceSettings.fromJson({
        'accent': 'custom',
        'customSeed': 0x22ffffff,
      }).accent,
      AppearanceAccent.gray,
    );
  });

  test(
    'system source uses Android channel; refresh and null fall back',
    () async {
      const channel = MethodChannel('glassseek/appearance');
      var calls = 0;
      int? system = 0xff159c55;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'getSystemAccent');
        calls++;
        return system;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final store = AppearanceStore();
      final controller = GlassAppearanceController(store);
      addTearDown(controller.dispose);
      await controller.restore();
      expect(calls, 0);
      await store.write(
        const AppearanceSettings(accent: AppearanceAccent.system),
      );
      await controller.restore();
      expect(calls, 1);
      expect(controller.systemAccent, system);
      final green = controller.schemeOf(Brightness.light).primary;
      expect(controller.usesMonochrome, isFalse);

      system = 0xff2946b5;
      await controller.refreshSystemAccent();
      expect(controller.schemeOf(Brightness.light).primary, isNot(green));

      system = null;
      await controller.refreshSystemAccent();
      expect(controller.usesMonochrome, isTrue);
      expect(
        controller.schemeOf(Brightness.dark).primary,
        AppearanceAccent.gray.schemeOf(Brightness.dark).primary,
      );
      expect((await store.read()).accent, AppearanceAccent.system);
    },
  );

  test('late wallpaper response cannot overwrite a manual selection', () async {
    final pending = Completer<int?>();
    final controller = GlassAppearanceController(
      AppearanceStore(),
      systemAccent: () => pending.future,
    );
    addTearDown(controller.dispose);
    await controller.set(
      const AppearanceSettings(accent: AppearanceAccent.system),
    );
    await controller.set(
      const AppearanceSettings(accent: AppearanceAccent.rose),
    );
    pending.complete(0xff0000ff);
    await Future<void>.delayed(Duration.zero);
    expect(controller.systemAccent, isNull);
    expect(
      controller.schemeOf(Brightness.light).primary,
      AppearanceAccent.rose.schemeOf(Brightness.light).primary,
    );
  });

  test(
    'palette generation keeps contrast across saturated and neutral seeds',
    () async {
      final controller = GlassAppearanceController(AppearanceStore());
      addTearDown(controller.dispose);
      for (final seed in [0xff000000, 0xffffffff, 0xfffff033, 0xff0000ff]) {
        await controller.set(
          AppearanceSettings(accent: AppearanceAccent.custom, customSeed: seed),
        );
        for (final brightness in Brightness.values) {
          final scheme = controller.schemeOf(brightness);
          expect(
            _contrast(scheme.primary, scheme.onPrimary),
            greaterThanOrEqualTo(4.5),
          );
          expect(
            _contrast(scheme.onSurface, scheme.surface),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
    },
  );

  testWidgets('Prism custom picker saves only a valid single color', (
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
          localizationsDelegates: const [_Strings()],
          builder: (context, child) => prism.ViewScope(
            size: MediaQuery.sizeOf(context),
            isMobile: true,
            child: child!,
          ),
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
    await tester.tap(find.byKey(const ValueKey('accent-custom')));
    await tester.pumpAndSettle();

    final hex = find.byKey(const ValueKey('appearance-hex-seed'));
    final apply = find.byKey(const ValueKey('appearance-apply-seed'));
    await tester.enterText(hex, 'invalid');
    await tester.pump();
    expect(tester.widget<prism.FilledButton>(apply).onPressed, isNull);
    expect(controller.value.accent, AppearanceAccent.gray);

    await tester.enterText(hex, '#3366CC');
    await tester.pumpAndSettle();
    await tester.ensureVisible(apply);
    await tester.tap(apply);
    await tester.pumpAndSettle();
    expect(controller.value.accent, AppearanceAccent.custom);
    expect(controller.value.customSeed, 0xff3366cc);
    expect((await store.read()).sameAs(controller.value), isTrue);
    expect(tester.takeException(), isNull);
  });
}
