import 'package:deepseek_glass/l10n.dart';
import 'package:deepseek_glass/ui/glass_controls.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

void main() {
  const trigger = ValueKey('quiet-ellipsis');
  const label = '回复更多操作';

  for (final reduced in [false, true]) {
    testWidgets('quiet overflow keeps its actions (reduced: $reduced)', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reduced);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      var selected = 0;
      await tester.pumpWidget(
        prism.PrismApp(
          liquidGlass: null,
          localizationsDelegates: const [GlassLocalizationsDelegate()],
          builder: (context, child) => prism.ViewScope(
            size: MediaQuery.sizeOf(context),
            isMobile: true,
            child: child!,
          ),
          home: prism.PrismScaffold(
            bar: const PreferredSize(
              preferredSize: Size.zero,
              child: SizedBox.shrink(),
            ),
            body: Center(
              child: GlassActionMenu(
                buttonKey: trigger,
                tooltip: label,
                quiet: true,
                items: [
                  prism.PopupMenuItem(label: '未启用', glyph: Glyphs.search),
                  prism.PopupMenuItem(
                    label: '继续处理',
                    glyph: Glyphs.check,
                    section: const prism.PopupMenuSection(),
                    onPressed: () => selected++,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final menu = find.byType(GlassActionMenu);
      expect(
        find.descendant(
          of: menu,
          matching: find.byType(prism.TonalButtonTheme),
        ),
        findsNothing,
      );
      expect(
        find.descendant(of: menu, matching: find.byType(prism.LiquidGlass)),
        findsNothing,
      );
      await tester.tap(find.byKey(trigger));
      await tester.pumpAndSettle();
      expect(find.text('未启用'), findsOneWidget);
      await tester.tap(find.text('继续处理'));
      await tester.pumpAndSettle();
      expect(selected, 1);
      expect(tester.takeException(), isNull);
    });
  }
}
