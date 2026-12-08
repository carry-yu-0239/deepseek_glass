import 'package:deepseek_glass/main.dart';
import 'package:deepseek_glass/screens/backup_sheet.dart';
import 'package:deepseek_glass/storage/local_store.dart';
import 'package:deepseek_glass/ui/prism_motion.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:prism_ui/prism_ui.dart' as prism;

void main() {
  testWidgets(
    'Prism composer, selection, history and API key settings are interactive',
    (tester) async {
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
      expect(find.byType(prism.TonalButtonGroup), findsNWidgets(2));
      expect(find.byType(prism.ElasticPress), findsWidgets);
      expect(find.byType(prism.PressSurface), findsWidgets);
      expect(find.text('GlassSeek'), findsOneWidget);

      final input = find.byKey(const ValueKey('composer-input'));
      expect(input, findsOneWidget);
      final focus = tester.widget<prism.TextField>(input).focusNode!;
      expect(focus.hasFocus, isFalse);

      await tester.tap(find.text('帮我分析代码'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<prism.TextField>(input).controller!.text,
        '帮我分析下面的代码：',
      );
      expect(
        focus.hasFocus,
        isFalse,
        reason: 'A suggestion must not open the keyboard.',
      );
      await tester.tap(input);
      await tester.pumpAndSettle();
      expect(focus.hasFocus, isTrue);
      await tester.tapAt(const Offset(15, 480));
      await tester.pumpAndSettle();
      expect(
        focus.hasFocus,
        isFalse,
        reason: 'Tapping the conversation dismisses editing.',
      );
      await tester.enterText(input, 'Hello');
      await tester.pump();
      expect(tester.widget<prism.TextField>(input).controller!.text, 'Hello');

      expect(find.text('深度思考'), findsNothing);
      expect(find.text('联网搜索'), findsNothing);
      expect(find.byKey(const ValueKey('send-stop')), findsOneWidget);
      expect(tester.takeException(), isNull);

      final dock = find.byKey(const ValueKey('native-chat-dock'));
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(of: dock, matching: find.text('历史')).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('对话历史'), findsWidgets);
      expect(find.byType(prism.ListRow), findsWidgets);
      await tester.tap(
        find.descendant(
          of: find.byType(prism.ListRow),
          matching: find.text('新对话'),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(
        find.descendant(of: dock, matching: find.text('设置')).first,
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('生成'), findsOneWidget);
      final keyField = find.byKey(const ValueKey('api-key'));
      expect(tester.widget<prism.TextField>(keyField).obscureText, isTrue);
      await tester.enterText(keyField, 'sk-test-only');
      await tester.tap(find.byKey(const ValueKey('reveal-key')));
      await tester.pumpAndSettle();
      expect(tester.widget<prism.TextField>(keyField).obscureText, isFalse);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('phone settings opens the independent encrypted backup sheet', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      buildGlassSeekApp(
        liquidGlass: null,
        store: LocalStore(),
        onProfileRestored: (_) => fail('Preview must not publish a profile'),
      ),
    );
    await tester.pumpAndSettle();
    final dock = find.byKey(const ValueKey('native-chat-dock'));
    await tester.tap(
      find.descendant(of: dock, matching: find.text('设置')).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('settings-backup')));
    await tester.pumpAndSettle();
    final sheet = find.byType(BackupSheet);
    expect(sheet, findsOneWidget);
    await tester.tap(find.descendant(of: sheet, matching: find.text('恢复备份')));
    await tester.pumpAndSettle();
    expect(find.text('选择并校验备份'), findsOneWidget);
    await tester.tap(find.text('选择并校验备份'));
    await tester.pumpAndSettle();
    expect(find.text('请输入备份口令。'), findsOneWidget);
    expect(find.text('恢复所选数据'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Prism arrival keeps one live child and honors reduced motion', (
    tester,
  ) async {
    Widget host(Object token, bool reduced) => MediaQuery(
      data: MediaQueryData(disableAnimations: reduced),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: PrismPresence(
          token: token,
          animateOnMount: true,
          child: Text(token.toString()),
        ),
      ),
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
