import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/ui/prism_motion.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/material.dart' as material;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

void main() {
  testWidgets('Prism composer, selection, history and API key settings are interactive', (tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // Shader capture requires a real GPU; exercise the real widget tree and routes.
    await tester.pumpWidget(buildGlassSeekApp(liquidGlass: null));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(prism.PrismScaffold), findsOneWidget);
    expect(find.byType(prism.TonalButtonGroup), findsOneWidget);
    expect(find.byType(prism.ElasticPress), findsWidgets);
    expect(find.byType(prism.PressSurface), findsWidgets);
    expect(find.text('GlassSeek'), findsOneWidget);
    final app = tester.widget<prism.PrismApp>(find.byType(prism.PrismApp));
    for (final theme in [app.theme!, app.darkTheme!]) {
      expect(theme.fontFamily, glassSeekFontFamily);
      expect(theme.bodyTextStyle.fontFamily, glassSeekFontFamily);
      expect(theme.displayTextStyle.fontFamily, glassSeekFontFamily);
    }
    final title = tester.widget<Text>(find.text('GlassSeek'));
    expect(title.style?.fontFamily, glassSeekFontFamily);
    final context = tester.element(find.byKey(const ValueKey('composer-input')));
    expect(prism.Theme.of(context).fontFamily, glassSeekFontFamily);
    expect(material.Theme.of(context).textTheme.bodyMedium?.fontFamily,
        glassSeekFontFamily);

    final input = find.byKey(const ValueKey('composer-input'));
    expect(input, findsOneWidget);
    await tester.tap(find.text('帮我分析代码'));
    await tester.pumpAndSettle();
    expect(tester.widget<prism.TextField>(input).controller!.text, '帮我分析下面的代码：');
    await tester.enterText(input, 'Hello');
    await tester.pump();
    expect(tester.widget<prism.TextField>(input).controller!.text, 'Hello');

    final toggle = find.ancestor(
      of: find.text('联网搜索'), matching: find.byType(prism.PressSurface),
    ).first;
    expect(tester.widget<prism.PressSurface>(toggle).selected, isFalse);
    await tester.tap(find.text('联网搜索'));
    await tester.pumpAndSettle();
    expect(tester.widget<prism.PressSurface>(toggle).selected, isTrue);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('history')));
    await tester.pumpAndSettle();
    expect(find.text('对话历史'), findsOneWidget);
    expect(find.byType(prism.ListRow), findsWidgets);
    await tester.tap(find.text('新对话'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey('settings')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('连接 DeepSeek'), findsOneWidget);
    expect(tester.widget<Text>(find.text('连接 DeepSeek')).style?.fontFamily,
        glassSeekFontFamily);
    final keyField = find.byKey(const ValueKey('api-key'));
    expect(tester.widget<prism.TextField>(keyField).obscureText, isTrue);
    await tester.enterText(keyField, 'sk-test-only');
    await tester.tap(find.byKey(const ValueKey('reveal-key')));
    await tester.pumpAndSettle();
    expect(tester.widget<prism.TextField>(keyField).obscureText, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Prism arrival keeps one live child and honors reduced motion', (tester) async {
    Widget host(Object token, bool reduced) => MediaQuery(
      data: MediaQueryData(disableAnimations: reduced),
      child: Directionality(textDirection: TextDirection.ltr,
        child: PrismPresence(token: token, animateOnMount: true, child: Text(token.toString()))),
    );
    await tester.pumpWidget(host('first', false));
    await tester.pump(const Duration(milliseconds: 80));
    expect(find.byType(prism.FadeThroughTransition), findsOneWidget);
    await tester.pumpWidget(host('second', false));
    await tester.pumpAndSettle();
    expect(find.text('first'), findsNothing);
    expect(find.text('second'), findsOneWidget);
    await tester.pumpWidget(host('third', true));
    await tester.pump();
    expect(find.text('third'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
