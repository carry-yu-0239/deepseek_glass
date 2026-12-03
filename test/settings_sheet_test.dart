import 'package:deepseek_glass/models/generation_settings.dart';
import 'package:deepseek_glass/screens/settings_sheet.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

const _bar = ValueKey('settings-actions');
const _appearance = ValueKey('settings-appearance');
const _usage = ValueKey('settings-usage');
const _save = ValueKey('settings-save');

Widget _settings({
  required VoidCallback onAppearance,
  required VoidCallback onUsage,
  required ValueChanged<GenerationSettings> onSave,
  double scale = 1,
}) => prism.PrismApp(
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(disableAnimations: true, textScaler: TextScaler.linear(scale)),
    child: child!,
  ),
  home: SettingsSheet(
    initialKey: '',
    initial: const GenerationSettings(),
    inline: true,
    onSave: (_, settings) async => onSave(settings),
    onAppearance: onAppearance,
    onUsage: onUsage,
  ),
);

void _viewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void _inOneToolbar() {
  for (final key in [_appearance, _usage, _save]) {
    expect(
      find.descendant(of: find.byKey(_bar), matching: find.byKey(key)),
      findsOneWidget,
    );
  }
}

void main() {
  testWidgets(
    'settings actions stay grouped and functional as settings scroll',
    (tester) async {
      _viewport(tester, const Size(390, 435));
      var appearances = 0;
      var usage = 0;
      var saves = 0;
      await tester.pumpWidget(
        _settings(
          onAppearance: () => appearances++,
          onUsage: () => usage++,
          onSave: (_) => saves++,
        ),
      );
      await tester.pumpAndSettle();

      _inOneToolbar();
      final top = tester.getTopLeft(find.byKey(_bar)).dy;
      for (final key in [_appearance, _usage]) {
        expect(
          tester.getCenter(find.byKey(key)).dy,
          closeTo(tester.getCenter(find.byKey(_save)).dy, 2),
        );
      }

      await tester.dragFrom(const Offset(188, 365), const Offset(0, -245));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.byKey(_bar)).dy, closeTo(top, 1));

      await tester.tap(find.byKey(_appearance));
      await tester.tap(find.byKey(_usage));
      await tester.tap(find.byKey(_save));
      await tester.pumpAndSettle();
      expect((appearances, usage, saves), (1, 1, 1));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('toolbar wraps at narrow widths with larger text', (
    tester,
  ) async {
    _viewport(tester, const Size(230, 490));
    await tester.pumpWidget(
      _settings(
        scale: 2.1,
        onAppearance: () {},
        onUsage: () {},
        onSave: (_) {},
      ),
    );
    await tester.pumpAndSettle();
    _inOneToolbar();

    final locations = [
      for (final key in [_appearance, _usage, _save])
        tester.getCenter(find.byKey(key)).dy.round(),
    ];
    expect(locations.toSet().length, greaterThan(1));
    expect(tester.takeException(), isNull);
  });
}
